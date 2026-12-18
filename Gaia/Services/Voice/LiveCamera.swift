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
    private var lastCapture: UInt64?

    var valid: Bool { lock.withLock { active } }

    func revoke() { lock.withLock { active = false } }

    func begin(at time: UInt64) -> Bool {
        lock.withLock {
            guard active, !processing else { return false }
            if let lastCapture, time < lastCapture || time - lastCapture < 1_000_000_000 { return false }
            processing = true
            lastCapture = time
            return true
        }
    }

    func finish(at time: UInt64? = nil) {
        lock.withLock {
            processing = false
            if let time { lastCapture = time }
        }
    }
}

enum LiveCameraFailure: Error {
    case unavailable, interrupted, encoding
}

protocol LiveCameraSource: AnyObject {
    func start(position: AVCaptureDevice.Position, grant: LiveCameraGrant, receive: @escaping @Sendable (Result<Data, LiveCameraFailure>) -> Void)
    func stop()
}

/// Capture session state is confined to a serial queue. This is a camera-only session:
/// adding or removing it must never change the call's audio route or capture audio.
final class LiveCameraCapture: NSObject, LiveCameraSource, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private static let queue = DispatchQueue(label: "gaia.live.camera", qos: .userInitiated)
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

    func start(position: AVCaptureDevice.Position, grant: LiveCameraGrant, receive: @escaping @Sendable (Result<Data, LiveCameraFailure>) -> Void) {
        Self.queue.async { [self] in
            guard grant.valid else { return }
            guard let device = Self.camera(at: position),
                  let input = try? AVCaptureDeviceInput(device: device) else {
                receive(.failure(.unavailable))
                return
            }
            let capture = AVCaptureSession()
            capture.automaticallyConfiguresApplicationAudioSession = false
            if capture.canSetSessionPreset(.vga640x480) { capture.sessionPreset = .vga640x480 }
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            guard capture.canAddInput(input) else { receive(.failure(.unavailable)); return }
            capture.addInput(input)
            guard capture.canAddOutput(output) else { receive(.failure(.unavailable)); return }
            capture.addOutput(output)
            if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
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
            if grant.valid { capture.startRunning() }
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

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let grant, let receive, let buffer = CMSampleBufferGetImageBuffer(sample),
              grant.begin(at: DispatchTime.now().uptimeNanoseconds) else { return }
        let angle = rotation?.videoRotationAngleForHorizonLevelCapture ?? 0
        guard let jpeg = Self.encode(CIImage(cvPixelBuffer: buffer), degrees: angle, context: context) else {
            receive(.failure(.encoding))
            return
        }
        if grant.valid { receive(.success(jpeg)) }
    }

    /// A new JPEG from the oriented pixel data omits device, location and photo metadata.
    static func encode(_ image: CIImage, degrees: CGFloat, context: CIContext) -> Data? {
        let rotated = image.transformed(by: CGAffineTransform(rotationAngle: -degrees * .pi / 180))
        let bounds = rotated.extent.integral
        guard !bounds.isEmpty, !bounds.isInfinite else { return nil }
        let scale = min(1, 640 / max(bounds.width, bounds.height))
        let scaled = rotated.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let rgb = CGColorSpace(name: CGColorSpace.sRGB),
              let frame = context.createCGImage(scaled, from: scaled.extent.integral, format: .RGBA8, colorSpace: rgb) else {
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

    @Published private(set) var running = false
    @Published private(set) var preview: UIImage?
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
    private var startup: Task<Void, Never>?
    private var background: AnyCancellable?

    init(makeSource: @escaping () -> LiveCameraSource = { LiveCameraCapture() },
         permission: @escaping () async -> Bool = { await AVCaptureDevice.requestAccess(for: .video) }) {
        self.makeSource = makeSource
        self.permission = permission
        background = NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    deinit {
        grant?.revoke()
        startup?.cancel()
        source?.stop()
    }

    func start(position: AVCaptureDevice.Position, send: @escaping SendFrame) {
        stop()
        self.position = position
        let token = LiveCameraGrant()
        grant = token
        running = true
        startup = Task { [weak self, permission] in
            guard token.valid, !Task.isCancelled else { return }
            let allowed = await permission()
            // iOS can return permission just before it reactivates the presenting scene.
            for _ in 0..<20 where allowed && UIApplication.shared.applicationState == .inactive {
                guard token.valid else { return }
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            guard let self, token.valid, !Task.isCancelled else { return }
            guard allowed else {
                stop()
                denied = true
                message = "Allow camera access in Settings to share video."
                return
            }
            guard UIApplication.shared.applicationState == .active else { stop(); return }
            canSwitch = position != .unspecified && hasTwoCameras
            let device = makeSource()
            source = device
            device.start(position: position, grant: token) { [weak self] result in
                Task { @MainActor in
                    guard let self, self.grant === token else { return }
                    await self.receive(result, token: token, send: send)
                }
            }
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            if token.valid && preview == nil { fail("Camera unavailable. Check other apps and try again.") }
        }
    }

    private func receive(_ result: Result<Data, LiveCameraFailure>, token: LiveCameraGrant, send: SendFrame) async {
        // Pace from the completed send, so an expensive first encode cannot create a burst.
        defer { token.finish(at: DispatchTime.now().uptimeNanoseconds) }
        guard case .success(let jpeg) = result else {
            fail("Camera unavailable or interrupted. Your voice call is still connected.")
            return
        }
        guard token.valid, UIApplication.shared.applicationState == .active else { return }
        do {
            guard try await send(jpeg, token), token.valid else { return }
            preview = UIImage(data: jpeg)
        } catch {
            if token.valid { fail("Camera sharing stopped. Try again when your connection is stable.") }
        }
    }

    private func fail(_ message: String) {
        stop()
        self.message = message
    }

    func stop() {
        grant?.revoke()
        grant = nil
        startup?.cancel()
        startup = nil
        source?.stop()
        source = nil
        canSwitch = false
        preview = nil
        running = false
        denied = false
        message = nil
    }
}
