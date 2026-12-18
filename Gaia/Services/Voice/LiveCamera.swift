import AVFoundation
import Combine
import CoreImage
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Scoped to one explicit camera start. Revocation also fences work already on the capture queue.
final class LiveCameraGrant: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    private var processing = false
    private var frameVisible = false
    private var previewID: UUID?
    private var lastCapture: UInt64?
    private var region: CGRect?

    // Normalized, unrotated sensor coordinates from the current viewfinder.
    // Don't transmit before SwiftUI has actually shown a nonempty preview.
    func attachPreview(_ id: UUID) {
        lock.withLock {
            previewID = id
            region = nil
            frameVisible = false
        }
    }

    func setVisibleRegion(_ value: CGRect?, for id: UUID) {
        lock.withLock {
            guard active, previewID == id, region != value else { return }
            region = value
            // A change during encoding or a queued write invalidates this frame,
            // even if the preview later returns to the same crop.
            frameVisible = false
        }
    }

    var canSendFrame: Bool { lock.withLock { active && frameVisible } }

    var valid: Bool { lock.withLock { active } }

    func revoke() { lock.withLock { active = false } }

    func begin(at time: UInt64) -> CGRect? {
        lock.withLock {
            guard active, !processing, let region else { return nil }
            if let lastCapture, time < lastCapture || time - lastCapture < 1_000_000_000 { return nil }
            processing = true
            frameVisible = true
            lastCapture = time
            return region
        }
    }

    func finish(at time: UInt64? = nil) {
        lock.withLock {
            processing = false
            frameVisible = false
            if let time { lastCapture = time }
        }
    }
}

enum LiveCameraFailure: Error {
    case unavailable, interrupted, encoding
}

/// Local capture cadence is independent of the grant's network sampling budget.
enum LivePreviewRate: Int, CaseIterable, Sendable {
    case standard = 30
    case smooth = 60

    var duration: CMTime { CMTime(value: 1, timescale: CMTimeScale(rawValue)) }

    static func supported(by format: AVCaptureDevice.Format, on device: AVCaptureDevice) -> [Self] {
        let limits = [
            device.isCenterStageActive ? format.videoFrameRateRangeForCenterStage : nil,
            device.isPortraitEffectActive ? format.videoFrameRateRangeForPortraitEffect : nil
        ].compactMap { $0 }
        return allCases.filter { rate in
            let supports: (AVFrameRateRange) -> Bool = {
                $0.minFrameDuration <= rate.duration && rate.duration <= $0.maxFrameDuration
            }
            return format.videoSupportedFrameRateRanges.contains(where: supports) && limits.allSatisfy(supports)
        }
    }

    func resolved(in options: [Self]) -> Self? {
        options.contains(self) ? self : options.first
    }
}

/// The preview layer may read the configured session on the main actor. Only
/// the capture queue configures its device, including changes during a call.
final class LiveCameraFeed: @unchecked Sendable {
    let session: AVCaptureSession
    let device: AVCaptureDevice
    let rates: [LivePreviewRate]
    let initialRate: LivePreviewRate?
    let grant: LiveCameraGrant

    init(session: AVCaptureSession, device: AVCaptureDevice, preferred: LivePreviewRate, grant: LiveCameraGrant) {
        self.grant = grant
        self.session = session
        self.device = device
        // Prefer a single format for both rates so a change does not restart the
        // session. Avoid high-resolution photo, HDR and high-speed capture modes.
        let current = device.activeFormat
        var format = current
        if !LivePreviewRate.supported(by: current, on: device).contains(.smooth) {
            let candidates = device.formats.filter {
                let dimensions = $0.formatDescription.dimensions
                let subtype = $0.formatDescription.mediaSubType
                return ((dimensions.width == 1280 && dimensions.height == 720) ||
                        (dimensions.width == 1920 && dimensions.height == 1080)) &&
                    (subtype == .init(rawValue: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) ||
                     subtype == .init(rawValue: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)) &&
                    LivePreviewRate.supported(by: $0, on: device).count == LivePreviewRate.allCases.count
            }
            format = candidates.min { $0.formatDescription.dimensions.width < $1.formatDescription.dimensions.width } ?? current
        }
        let supported = LivePreviewRate.supported(by: format, on: device)
        if let rate = preferred.resolved(in: supported),
           Self.apply(rate, format: format, to: device, in: session) {
            rates = supported
            initialRate = rate
        } else {
            // Let the platform choose its default on fixed-rate external cameras.
            rates = []
            initialRate = nil
        }
    }

    private static func apply(_ rate: LivePreviewRate, format: AVCaptureDevice.Format,
                              to device: AVCaptureDevice, in session: AVCaptureSession) -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        do { try device.lockForConfiguration() } catch { return false }
        defer { device.unlockForConfiguration() }
        guard LivePreviewRate.supported(by: format, on: device).contains(rate) else { return false }
        if device.activeFormat != format { device.activeFormat = format }
        if device.isAutoVideoFrameRateEnabled { device.isAutoVideoFrameRateEnabled = false }
        device.activeVideoMinFrameDuration = rate.duration
        device.activeVideoMaxFrameDuration = rate.duration
        return true
    }

    // Keep the old surface alive until stopRunning / commitConfiguration
    // has completed. The main actor never waits on the session queue.
    static func afterCaptureWork(_ action: @escaping @MainActor @Sendable () -> Void) {
        LiveCameraCapture.queue.async { DispatchQueue.main.async(execute: action) }
    }

    func change(to rate: LivePreviewRate) async -> Bool {
        await withCheckedContinuation { completion in
            LiveCameraCapture.queue.async { [self] in
                guard grant.valid, session.isRunning, rates.contains(rate) else {
                    completion.resume(returning: false)
                    return
                }
                completion.resume(returning: Self.apply(rate, format: device.activeFormat, to: device, in: session))
            }
        }
    }
}

protocol LiveCameraSource: AnyObject {
    func start(position: AVCaptureDevice.Position, grant: LiveCameraGrant, rate: LivePreviewRate,
               preview: @escaping @MainActor @Sendable (LiveCameraFeed) -> Void,
               receive: @escaping @Sendable (Result<Data, LiveCameraFailure>) -> Void)
    func stop()
}

/// Capture session state is confined to a serial queue. This is a camera-only session:
/// adding or removing it must never change the call's audio route or capture audio.
final class LiveCameraCapture: NSObject, LiveCameraSource, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    fileprivate static let queue = DispatchQueue(label: "gaia.live.camera", qos: .userInitiated)
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var session: AVCaptureSession?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var tokens: [NSObjectProtocol] = []
    private var grant: LiveCameraGrant?
    private var receive: (@Sendable (Result<Data, LiveCameraFailure>) -> Void)?

    static func camera(at position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        // An explicit lens choice must never silently fall back to a different camera.
        if position == .unspecified { return AVCaptureDevice.default(for: .video) }
        return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
    }

    func start(position: AVCaptureDevice.Position, grant: LiveCameraGrant, rate: LivePreviewRate,
               preview: @escaping @MainActor @Sendable (LiveCameraFeed) -> Void,
               receive: @escaping @Sendable (Result<Data, LiveCameraFailure>) -> Void) {
        Self.queue.async { [self] in
            guard grant.valid else { return }
            guard let device = Self.camera(at: position),
                  let input = try? AVCaptureDeviceInput(device: device) else {
                receive(.failure(.unavailable))
                return
            }
            let capture = AVCaptureSession()
            capture.automaticallyConfiguresApplicationAudioSession = false
            // A sharp local preview. The encoder still limits transmitted JPEGs to 640 px.
            if capture.canSetSessionPreset(.hd1280x720) {
                capture.sessionPreset = .hd1280x720
            } else if capture.canSetSessionPreset(.vga640x480) {
                capture.sessionPreset = .vga640x480
            }
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            guard capture.canAddInput(input) else { receive(.failure(.unavailable)); return }
            capture.addInput(input)
            guard capture.canAddOutput(output) else { receive(.failure(.unavailable)); return }
            capture.addOutput(output)
            Self.useSensorCoordinates(output.connection(with: .video))
            let feed = LiveCameraFeed(session: capture, device: device, preferred: rate, grant: grant)
            rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
            output.setSampleBufferDelegate(self, queue: Self.queue)
            tokens = [AVCaptureSession.wasInterruptedNotification, AVCaptureSession.runtimeErrorNotification].map { name in
                NotificationCenter.default.addObserver(forName: name, object: capture, queue: nil) { _ in
                    grant.revoke()
                    receive(.failure(.interrupted))
                }
            }
            self.grant = grant
            self.receive = receive
            session = capture
            guard grant.valid else { return }
            capture.startRunning()
            guard capture.isRunning, grant.valid else { receive(.failure(.interrupted)); return }
            Task { @MainActor in
                if grant.valid { preview(feed) }
            }
        }
    }

    func stop() {
        Self.queue.async { [self] in
            tokens.forEach(NotificationCenter.default.removeObserver)
            tokens = []
            receive = nil
            grant = nil
            session?.stopRunning()
            session = nil
            rotation = nil
        }
    }

    // Some iPad front cameras rotate buffers by 180° by default. Crop in
    // sensor coordinates and apply the capture coordinator's angle exactly once.
    private static func useSensorCoordinates(_ connection: AVCaptureConnection?) {
        guard let connection else { return }
        if connection.isVideoRotationAngleSupported(0) { connection.videoRotationAngle = 0 }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let grant, let receive, let buffer = CMSampleBufferGetImageBuffer(sample),
              let region = grant.begin(at: DispatchTime.now().uptimeNanoseconds) else { return }
        let angle = rotation?.videoRotationAngleForHorizonLevelCapture ?? 0
        let image = CIImage(cvPixelBuffer: buffer)
        guard let bounds = Self.visibleBounds(of: image.extent, region: region) else { grant.finish(); return }
        guard let jpeg = Self.encode(image.cropped(to: bounds), degrees: angle, context: context) else {
            receive(.failure(.encoding))
            return
        }
        guard grant.canSendFrame else { grant.finish(); return }
        receive(.success(jpeg))
    }

    /// AVFoundation's normalized origin is top left. Core Image's is bottom left.
    /// Round inward so even the edge pixels are inside the visible frame.
    static func visibleBounds(of image: CGRect, region: CGRect) -> CGRect? {
        guard !image.isEmpty, !image.isInfinite, !region.isEmpty, !region.isInfinite else { return nil }
        let crop = region.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !crop.isEmpty else { return nil }
        let x = ceil(image.minX + crop.minX * image.width)
        let y = ceil(image.minY + (1 - crop.maxY) * image.height)
        let width = floor(image.minX + crop.maxX * image.width) - x
        let height = floor(image.minY + (1 - crop.minY) * image.height) - y
        guard width > 0, height > 0 else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// A new JPEG from the oriented pixel data omits device, location and photo metadata.
    static func encode(_ image: CIImage, degrees: CGFloat, context: CIContext) -> Data? {
        let rotated = image.transformed(by: CGAffineTransform(rotationAngle: -degrees * .pi / 180))
        let bounds = rotated.extent
        guard !bounds.isEmpty, !bounds.isInfinite else { return nil }
        let scale = min(1, 640 / max(bounds.width, bounds.height))
        // Scaling an offset crop and rounding both edges outward can add a pixel.
        let scaled = rotated.transformed(by: CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let output = CGRect(x: 0, y: 0, width: max(1, (bounds.width * scale).rounded()),
                            height: max(1, (bounds.height * scale).rounded()))
        guard let rgb = CGColorSpace(name: CGColorSpace.sRGB),
              let frame = context.createCGImage(scaled, from: output, format: .RGBA8, colorSpace: rgb) else {
            return nil
        }
        for quality in [0.75, 0.55, 0.35] {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
                return nil
            }
            CGImageDestinationAddImage(destination, frame, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            if CGImageDestinationFinalize(destination), data.length <= LiveVoiceProtocol.maxVideoBytes {
                return data as Data
            }
        }
        return nil
    }
}

@MainActor final class LiveCamera: ObservableObject {
    typealias SendFrame = @Sendable (Data, LiveCameraGrant) async throws -> Bool

    // Capture can stop during the full-screen transition, e.g. if access
    // is denied. Keep ownership of the underlying call until dismissal.
    var previewPresented = false
    var coversCall: Bool { running || previewPresented }

    @Published private(set) var running = false
    @Published private(set) var feed: LiveCameraFeed?
    @Published private(set) var hasSentFrame = false
    @Published private(set) var previewRate: LivePreviewRate?
    @Published private(set) var changingRate = false
    private var preferredRate: LivePreviewRate = .standard
    @Published private(set) var message: String?
    @Published private(set) var denied = false
    private(set) var position: AVCaptureDevice.Position = .unspecified
    private(set) var canSwitch = false
    var hasTwoCameras: Bool {
        LiveCameraCapture.camera(at: .front) != nil && LiveCameraCapture.camera(at: .back) != nil
    }
    var capturing: Bool { source != nil }

    private let makeSource: () -> LiveCameraSource
    private let permission: () async -> Bool
    private var source: LiveCameraSource?
    private var grant: LiveCameraGrant?
    private var captureTask: Task<Void, Never>?
    private var frameDeadline: ContinuousClock.Instant?
    private let sleepUntil: @MainActor (ContinuousClock.Instant) async throws -> Void
    private static let deliveryTimeout: Duration = .seconds(10)
    private var background: AnyCancellable?

    init(makeSource: @escaping () -> LiveCameraSource = { LiveCameraCapture() },
         sleepUntil: @escaping @MainActor (ContinuousClock.Instant) async throws -> Void = {
             try await Task.sleep(until: $0, clock: .continuous)
         },
         permission: @escaping () async -> Bool = { await AVCaptureDevice.requestAccess(for: .video) }) {
        self.makeSource = makeSource
        self.sleepUntil = sleepUntil
        self.permission = permission
        background = NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    deinit {
        grant?.revoke()
        captureTask?.cancel()
        source?.stop()
    }

    func start(position: AVCaptureDevice.Position, send: @escaping SendFrame) {
        // A flip replaces the grant but keeps the same full-screen presentation.
        resetCapture()
        self.position = position
        let token = LiveCameraGrant()
        grant = token
        if !running { running = true }
        captureTask = Task { [weak self, permission, sleepUntil] in
            guard token.valid, !Task.isCancelled else { return }
            let allowed = await permission()
            // iOS can return permission just before it reactivates the presenting scene.
            for _ in 0..<20 where allowed && UIApplication.shared.applicationState == .inactive {
                guard token.valid else { return }
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            guard token.valid, !Task.isCancelled else { return }
            guard allowed else {
                self?.fail("Allow camera access in Settings to share video.")
                self?.denied = true
                return
            }
            guard UIApplication.shared.applicationState == .active else { self?.stop(); return }
            self?.open(position: position, token: token, send: send)

            // Successful sends advance the deadline. Keep a single sleeper for this
            // grant and never let a skipped write keep a stale preview alive.
            while let deadline = self?.frameDeadline {
                do { try await sleepUntil(deadline) } catch { return }
                guard let self, self.grant === token, token.valid, !Task.isCancelled else { return }
                if frameDeadline == deadline {
                    fail(!hasSentFrame
                        ? "Camera unavailable. Check other apps and try again."
                        : "Camera sharing stopped because no new frames were sent. Your voice call is still connected.")
                    return
                }
            }
        }
    }

    private func open(position: AVCaptureDevice.Position, token: LiveCameraGrant, send: @escaping SendFrame) {
        canSwitch = position != .unspecified && hasTwoCameras
        let device = makeSource()
        source = device
        frameDeadline = ContinuousClock.now.advanced(by: Self.deliveryTimeout)
        device.start(position: position, grant: token, rate: preferredRate, preview: { [weak self] feed in
            guard let self, self.grant === token, token.valid else { return }
            self.previewRate = feed.initialRate
            self.feed = feed
        }) { [weak self] result in
            Task { @MainActor in
                guard let self, self.grant === token else { return }
                await self.receive(result, token: token, send: send)
            }
        }
    }

    private func receive(_ result: Result<Data, LiveCameraFailure>, token: LiveCameraGrant, send: SendFrame) async {
        // Pace from the completed send, so an expensive first encode cannot create a burst.
        defer { token.finish(at: DispatchTime.now().uptimeNanoseconds) }
        guard case .success(let jpeg) = result else {
            fail("Camera unavailable or interrupted. Your voice call is still connected.")
            return
        }
        guard token.canSendFrame, UIApplication.shared.applicationState == .active else { return }
        do {
            guard try await send(jpeg, token), token.valid else { return }
            frameDeadline = ContinuousClock.now.advanced(by: Self.deliveryTimeout)
            if !hasSentFrame { hasSentFrame = true }
        } catch {
            if token.valid { fail("Camera sharing stopped. Try again when your connection is stable.") }
        }
    }

    func setPreviewRate(_ rate: LivePreviewRate) async -> Bool {
        guard let feed, let grant, grant.valid, !changingRate, feed.rates.contains(rate) else { return false }
        guard rate != previewRate else { return true }
        changingRate = true
        let changed = await feed.change(to: rate)
        guard self.grant === grant, grant.valid else { return true }
        changingRate = false
        if changed {
            preferredRate = rate
            previewRate = rate
        }
        return changed
    }

    private func fail(_ message: String) {
        stop()
        self.message = message
    }

    func stop() {
        guard running || denied || message != nil else { return }
        resetCapture()
        running = false
    }

    private func resetCapture() {
        grant?.revoke()
        grant = nil
        captureTask?.cancel()
        captureTask = nil
        frameDeadline = nil
        source?.stop()
        source = nil
        canSwitch = false
        feed = nil
        previewRate = nil
        changingRate = false
        hasSentFrame = false
        denied = false
        message = nil
    }
}
