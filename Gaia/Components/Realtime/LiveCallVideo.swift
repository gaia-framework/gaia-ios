import AVFoundation
import GaiaSDK
import SwiftUI

struct LiveCameraInfo: View {
    let model: VoiceModel

    private var help: String {
        if !model.supportsCamera { return "Talk and listen at the same time. Give instructions aloud." }
        if model.capabilities.textContext { return "Talk or type during the call. Camera sharing starts off." }
        return "Talk and listen at the same time. Give instructions aloud. Camera sharing starts off."
    }

    var body: some View {
        Label {
            Text(help)
                .font(.footnote)
                .foregroundStyle(VoiceDetailStyle.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: model.supportsCamera ? "video.slash" : "mic")
                .foregroundStyle(Color.gaiaAccentBlue)
        }
        .labelStyle(.titleAndIcon)
        .accessibilityElement(children: .combine)
    }
}

/// Shared by the full call and the expanded chat panel. A hidden panel never owns an open camera.
struct LiveCallVideo: View {
    @ObservedObject var camera: LiveCamera
    @ObservedObject var manager: VoiceSessionManager
    let compact: Bool
    var showsCompanion = false

    private var state: LiveVoiceState { manager.liveState }
    private var model: VoiceModel? { manager.model }

    @State private var confirming = false
    @State private var chooseCamera = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.openURL) private var openURL

    private var modelName: String { model?.displayName ?? "Live voice" }

    private var sharingNotice: String {
        let fps = manager.liveSession?.videoStreamFps
        var notice = fps.map { "GAIA streams video to \(modelName) at up to \($0) fps." }
            ?? "GAIA sends up to one frame per second to \(modelName)."
        if let model, model.toolHandlingModes.contains(.responses) {
            switch model.delegationMode(for: manager.toolHandling) {
            case "client": break
            case "responses": notice += " The provider may also send selected frames to a reasoning model."
            default: notice += " If the call uses Provider (Responses), a reasoning model may also receive selected frames."
            }
        }
        return notice + " Muting your microphone doesn’t stop the camera."
    }

    var body: some View {
        Group {
            if compact {
                VStack(spacing: 8) {
                    if !state.rollingCaptions.isEmpty {
                        captions
                    }
                    if state.cameraAvailable { controls }
                }
            } else {
                VStack(spacing: 0) {
                    GeometryReader { geometry in
                        ScrollView {
                            callContent(height: geometry.size.height)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                    if state.cameraAvailable {
                        controls.frame(maxWidth: 560).padding(.vertical, 6)
                    }
                }
            }
        }
        .alert("Share your camera?", isPresented: $confirming) {
            Button(dismissing: "Cancel", role: .cancel)
            if chooseCamera {
                Button("Share back camera") { if scenePhase == .active { manager.liveSession?.shareCamera(position: .back) } }
                Button("Share front camera") { if scenePhase == .active { manager.liveSession?.shareCamera(position: .front) } }
            } else {
                Button("Share camera") { if scenePhase == .active { manager.liveSession?.shareCamera(position: .unspecified) } }
            }
        } message: {
            Text(sharingNotice)
        }
        .onChange(of: scenePhase) { _, phase in
            // The system permission prompt can temporarily deactivate a scene.
            if phase != .active { confirming = false }
            if phase == .background || (phase != .active && camera.capturing) { camera.stop() }
        }
        .onChange(of: state.cameraAvailable) { _, available in
            if !available { confirming = false; camera.stop() }
        }
    }

    private func callContent(height: CGFloat) -> some View {
        let small = height < 420
        return VStack(spacing: small ? 10 : 16) {
            VStack(spacing: 6) {
                Text(modelName).font(.headline)
                    .multilineTextAlignment(.center)
                Text(Duration.seconds(state.duration).formatted(.time(pattern: .minuteSecond)))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            if showsCompanion {
                VoiceCompanion(manager).frame(height: min(height * 0.4, 260))
            } else if !typeSize.isAccessibilitySize {
                AudioVisualizerView(inputLevel: CGFloat(state.inputLevel), assistantLevel: CGFloat(state.outputLevel),
                                    isAssistantSpeaking: state.outputLevel > 0.03, isMuted: state.muted,
                                    height: max(72, min(190, height * 0.34)))
            }
            captions
        }
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, minHeight: max(0, height - 8))
    }

    private var controls: some View {
        VStack(spacing: 8) {
            if let message = camera.message {
                Text(message).font(.footnote)
                    .foregroundStyle(VoiceDetailStyle.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("voice.camera.error")
            }
            if camera.denied, let url = URL(string: UIApplication.openSettingsURLString) {
                HStack {
                    Button("Dismiss") { camera.stop() }
                        .frame(minHeight: 44)
                    Button("Open Settings") { openURL(url) }
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
            } else {
                Button {
                    chooseCamera = camera.hasTwoCameras
                    confirming = true
                } label: {
                    Label("Share camera", systemImage: "video")
                        .font(.body.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.bordered)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .tint(Color.gaiaAccentBlue)
                .accessibilityHint("Review sharing before the camera starts.")
                .accessibilityIdentifier("voice.camera.toggle")
            }
        }
    }

    private var captions: some View {
        let lines = state.rollingCaptions
        return VStack(alignment: .leading, spacing: compact ? 6 : 12) {
            if lines.isEmpty {
                Label(state.muted ? "Microphone muted" : "Listening", systemImage: state.muted ? "mic.slash" : "waveform")
                    .font(.subheadline.weight(.medium))
                Text("Live captions appear here. Open Call details for the full transcript.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(lines) { line in
                let user = line.speaker == "user"
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                    : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
                layout {
                    Text(user ? "You" : "GAIA")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(user ? VoiceDetailStyle.secondaryText : Color.gaiaAccentBlue)
                        .frame(minWidth: 36, alignment: .leading)
                    let lineLimit: Int? = if compact {
                        2
                    } else if typeSize.isAccessibilitySize { nil } else { 3 }
                    Text(line.text)
                        .font(compact ? .subheadline : .body)
                        .foregroundStyle(line.isPreview ? VoiceDetailStyle.secondaryText : Color.primary)
                        .lineLimit(lineLimit)
                        .truncationMode(.head)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(user ? "You" : "GAIA")
                .accessibilityValue(line.text)
            }
        }
        .padding(compact ? 10 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: compact ? 12 : 18))
        .privacySensitive()
    }
}

/// A stable presenter survives replacement of the active call controls by
/// the ended screen, or collapse of the inline panel during hangup.
struct LiveCameraPresenter: View {
    @ObservedObject var camera: LiveCamera
    let manager: VoiceSessionManager
    let tasks: VoiceTaskReview
    let onEnd: () -> Void
    let onReview: () -> Void
    @State private var reviewRequested = false

    private func dismissed() {
        camera.previewPresented = false
        defer { reviewRequested = false }
        guard reviewRequested, manager.liveSession?.camera === camera,
              manager.liveState.connection == .active, tasks.needsAttention else { return }
        onReview()
    }

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .fullScreenCover(isPresented: Binding(
                get: { camera.running },
                set: { if !$0, camera.running { camera.stop() } }
            ), onDismiss: dismissed) {
                LiveCameraScreen(camera: camera, manager: manager, tasks: tasks, onEnd: onEnd) {
                    reviewRequested = true
                    camera.stop()
                }
                .onAppear { camera.previewPresented = true }
            }
    }
}

/// Direct hardware preview. Neither the JPEG encoder nor the WebSocket drives this layer.
private struct LiveCameraPreview: UIViewRepresentable {
    let feed: LiveCameraFeed

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        private var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        private var rotation: AVCaptureDevice.RotationCoordinator?
        private var observation: NSKeyValueObservation?
        private var previewObservation: NSKeyValueObservation?
        private let previewID = UUID()
        private var feed: LiveCameraFeed?
        private var oriented = false

        override func layoutSubviews() {
            super.layoutSubviews()
            updateFraming()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateFraming()
        }

        private func updateFraming() {
            guard oriented, let feed, feed.grant.valid else { return }
            guard window != nil, !bounds.isEmpty, preview.isPreviewing else {
                feed.grant.setVisibleRegion(nil, for: previewID)
                return
            }
            let rect = preview.metadataOutputRectConverted(fromLayerRect: bounds)
            feed.grant.setVisibleRegion(rect.isEmpty || rect.isInfinite ? nil : rect, for: previewID)
        }

        func retire() {
            guard let old = feed else { return }
            oriented = false
            old.grant.setVisibleRegion(nil, for: previewID)
            observation = nil
            previewObservation = nil
            rotation = nil
            LiveCameraFeed.afterCaptureWork { [self] in
                guard feed === old else { return }
                preview.session = nil
                feed = nil
            }
        }

        func show(_ feed: LiveCameraFeed) {
            guard self.feed !== feed, feed.grant.valid else { return }
            self.feed = feed
            oriented = false
            feed.grant.attachPreview(previewID)
            preview.videoGravity = .resizeAspectFill
            preview.session = feed.session
            previewObservation = preview.observe(\.isPreviewing, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.updateFraming() }
            }
            let coordinator = AVCaptureDevice.RotationCoordinator(device: feed.device, previewLayer: preview)
            rotation = coordinator
            observation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) {
                [weak self] coordinator, _ in
                let angle = coordinator.videoRotationAngleForHorizonLevelPreview
                Task { @MainActor [weak self, weak coordinator] in
                    guard let self, let coordinator, rotation === coordinator,
                          self.feed?.grant.valid == true, let connection = preview.connection else { return }
                    if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
                    oriented = true
                    updateFraming()
                }
            }
        }
    }

    func makeUIView(context _: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface, context _: Context) { view.show(feed) }
    static func dismantleUIView(_ view: Surface, coordinator _: ()) { view.retire() }
}

private struct LiveCameraScreen: View {
    @ObservedObject var camera: LiveCamera
    @ObservedObject var manager: VoiceSessionManager
    @ObservedObject var tasks: VoiceTaskReview
    let onEnd: () -> Void
    let onReview: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize

    private var state: LiveVoiceState { manager.liveState }
    @State private var rateUnavailable = false

    private var status: String {
        guard camera.hasSentFrame else { return "Starting camera…" }
        switch camera.position {
        case .back: return "Sharing back camera"
        case .front: return "Sharing front camera"
        default: return "Sharing camera"
        }
    }

    var body: some View {
        GeometryReader { bounds in
            let wide = bounds.size.width > bounds.size.height && bounds.size.width >= 580
            if wide {
                HStack(spacing: 0) {
                    viewfinder
                    VStack(spacing: 12) {
                        header
                        Spacer(minLength: 0)
                        if typeSize.isAccessibilitySize || bounds.size.height < 360 {
                            ScrollView { VStack(spacing: 8) { callUpdates } }
                                .scrollBounceBehavior(.basedOnSize)
                        } else {
                            callUpdates
                        }
                        Spacer(minLength: 0)
                        controls
                    }
                    .frame(width: max(264, min(360, bounds.size.width * 0.38)))
                    .padding(.vertical, 8)
                }
            } else {
                VStack(spacing: 12) {
                    header
                    viewfinder
                    callUpdates
                    controls
                }
                .padding(.vertical, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled()
        .alert("Couldn’t change preview speed", isPresented: $rateUnavailable) {
            Button(dismissing: "OK", role: .cancel)
        } message: {
            Text("The camera is still sharing at its previous speed.")
        }
        .accessibilityAction(.escape) { camera.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background || (phase != .active && camera.capturing) { camera.stop() }
        }
        .onChange(of: state.cameraAvailable) { _, available in
            if !available { camera.stop() }
        }
        .onDisappear { if camera.running { camera.stop() } }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { sharingLabel.fixedSize(); Spacer(); stopButton.fixedSize() }
            VStack(spacing: 10) { sharingLabel; stopButton }
        }
        .padding(.horizontal, 16)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    @ViewBuilder private var sharingLabel: some View {
        if let rate = camera.previewRate, let rates = camera.feed?.rates, rates.count > 1 {
            Menu {
                Section("Preview frame rate") {
                    ForEach(rates, id: \.self) { option in
                        Button {
                            Task {
                                if !(await camera.setPreviewRate(option)), camera.running { rateUnavailable = true }
                            }
                        } label: {
                            if option == rate { Label("\(option.rawValue) fps", systemImage: "checkmark") }
                            else { Text("\(option.rawValue) fps") }
                        }
                    }
                }
                if let fps = manager.liveSession?.videoStreamFps {
                    Text("Video stream up to \(fps) fps, limited by the preview speed and connection.")
                } else {
                    Text("GAIA receives up to one frame per second.")
                }
            } label: {
                statusLabel(rate: rate, adjustable: true)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .disabled(camera.changingRate)
            .accessibilityLabel("\(status), preview frame rate")
            .accessibilityValue("\(rate.rawValue) frames per second")
            .accessibilityHint("Sets the camera capture speed. Sharing stays within the call’s frame rate limit.")
            .accessibilityIdentifier("voice.camera.rate")
        } else {
            statusLabel(rate: camera.previewRate, adjustable: false)
                .accessibilityIdentifier("voice.camera.status")
        }
    }

    private func statusLabel(rate: LivePreviewRate?, adjustable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(status, systemImage: "video.fill")
                .font(.subheadline.weight(.semibold))
            if let rate {
                HStack(spacing: 5) {
                    Text("Preview · \(rate.rawValue) fps")
                    if adjustable { Image(systemName: "chevron.up.chevron.down").imageScale(.small) }
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.8))
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private var stopButton: some View {
        Button(action: camera.stop) {
            Text("Stop sharing")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(.white, in: Capsule())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
        .accessibilityHint("Keeps the voice call connected.")
        .accessibilityIdentifier("voice.camera.toggle")
    }

    private var viewfinder: some View {
        ZStack {
            if let feed = camera.feed, scenePhase == .active {
                LiveCameraPreview(feed: feed)
                    .id(ObjectIdentifier(feed))
                    .accessibilityLabel("Live camera preview")
                    .privacySensitive()
            } else {
                ProgressView().tint(.white).accessibilityLabel("Starting camera")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .allowsHitTesting(false)
    }

    @ViewBuilder private var callUpdates: some View {
        if let notice = tasks.cameraAttentionLabel {
            Button(action: onReview) {
                VStack(spacing: 2) {
                    Label(notice, systemImage: "exclamationmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                    Text("Stop sharing to review").font(.caption)
                }
                .foregroundStyle(.yellow)
                .frame(minHeight: 44)
                .padding(.horizontal, 16)
                .background(Color.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(notice). Stop sharing to review.")
            .accessibilityHint("Opens Activity and keeps your voice call connected.")
            .accessibilityIdentifier("voice.camera.review")
            .onAppear { UIAccessibility.post(notification: .announcement, argument: notice) }
        }
        caption
    }

    private var captionLineLimit: Int {
        if tasks.needsAttention { return 1 }
        return typeSize.isAccessibilitySize ? 2 : 3
    }

    private var caption: some View {
        Group {
            if let line = state.currentCameraCaption {
                let speaker = line.speaker == "user" ? "You" : "GAIA"
                VStack(spacing: 4) {
                    Text(speaker).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                    Text(line.text)
                        .font(.body)
                        .lineLimit(captionLineLimit, reservesSpace: true)
                        .truncationMode(.head)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(speaker)
                .accessibilityValue(line.text)
                .privacySensitive()
            } else {
                Label(state.muted ? "Microphone muted" : "Listening", systemImage: state.muted ? "mic.slash" : "waveform")
                    .font(.subheadline.weight(.medium))
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 580)
        .padding(.horizontal, 18)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            control(state.muted ? "Unmute microphone" : "Mute microphone",
                    symbol: state.muted ? "mic.slash.fill" : "mic.fill", selected: state.muted) {
                manager.isMuted.toggle()
            }
            .accessibilityHint("Camera sharing stays on.")
            if camera.canSwitch {
                let front = camera.position == .front
                control(front ? "Switch to back camera" : "Switch to front camera",
                        symbol: "arrow.triangle.2.circlepath.camera.fill") {
                    manager.liveSession?.shareCamera(position: front ? .back : .front)
                }
                .accessibilityIdentifier("voice.camera.flip")
            }
            control(state.outputMuted ? "Unmute speaker" : "Mute speaker",
                    symbol: state.outputMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", selected: state.outputMuted) {
                manager.liveSession?.setOutputMuted(!state.outputMuted)
            }
            control("End call", symbol: "phone.down.fill", destructive: true) {
                guard camera.running else { return }
                onEnd()
            }
            .accessibilityIdentifier("voice.camera.end")
        }
    }

    private func control(_ title: String, symbol: String, selected: Bool = false,
                         destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            let fillColor: Color = if destructive {
                Color.red
            } else if selected { .white } else { .white.opacity(0.18) }
            Image(systemName: symbol)
                .font(.title3.weight(.medium))
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .foregroundStyle(selected ? .black : .white)
                .frame(width: 52, height: 52)
                .background(fillColor, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
    }
}
