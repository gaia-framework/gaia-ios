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
    let state: LiveVoiceState
    let model: VoiceModel?
    let compact: Bool
    let start: (AVCaptureDevice.Position) -> Void
    var companion: VoiceSessionManager?

    @State private var confirming = false
    @State private var chooseCamera = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.openURL) private var openURL

    private var modelName: String { model?.displayName ?? "Live voice" }

    private var sharingNotice: String {
        var notice = "GAIA sends up to one frame per second to \(modelName)."
        if model?.toolHandlingModes.contains(.responses) == true {
            notice += " When using Provider (Responses), a reasoning model may also receive selected frames."
        }
        return notice + " Muting your microphone doesn’t stop the camera."
    }

    var body: some View {
        Group {
            if compact {
                VStack(spacing: 8) {
                    if camera.running { preview(height: verticalSize == .compact ? 84 : 116) }
                    if !state.rollingCaptions.isEmpty && (!camera.running || (verticalSize != .compact && !typeSize.isAccessibilitySize)) { captions }
                    if state.cameraAvailable { controls }
                }
            } else {
                VStack(spacing: 0) {
                    GeometryReader { geometry in
                        ScrollView {
                            callContent(height: geometry.size.height)
                        }
                    }
                    if state.cameraAvailable {
                        controls.frame(maxWidth: 560).padding(.vertical, 6)
                    }
                }
            }
        }
        .alert("Share your camera?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            if chooseCamera {
                Button("Share back camera") { if scenePhase == .active { start(.back) } }
                Button("Share front camera") { if scenePhase == .active { start(.front) } }
            } else {
                Button("Share camera") { if scenePhase == .active { start(.unspecified) } }
            }
        } message: {
            Text(sharingNotice)
        }
        .onChange(of: scenePhase) { _, phase in
            // The system permission prompt can temporarily deactivate a scene.
            if phase == .background || (phase != .active && camera.capturing) { camera.stop() }
        }
        .onDisappear { camera.stop() }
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
            if camera.running {
                preview(height: max(100, min(510, height * 0.48, height - (small ? 190 : 224))))
            } else if let companion {
                VoiceCompanion(companion).frame(height: min(height * 0.4, 260))
            } else if !typeSize.isAccessibilitySize {
                AudioVisualizerView(inputLevel: CGFloat(state.inputLevel), assistantLevel: CGFloat(state.outputLevel),
                                    isAssistantSpeaking: state.outputLevel > 0.03, isMuted: state.muted,
                                    height: max(72, min(190, height * 0.34)))
            }
            captions
        }
        .frame(maxWidth: camera.running ? 680 : 560)
        .frame(maxWidth: .infinity, minHeight: max(0, height - 8))
    }

    @ViewBuilder private func preview(height: CGFloat) -> some View {
        ZStack {
            Color.black
            if let frame = camera.preview {
                Image(uiImage: frame)
                    .resizable().scaledToFit()
                    .accessibilityLabel("Shared camera frame")
                    .privacySensitive()
            } else {
                ProgressView("Starting camera…").tint(.white).foregroundStyle(.white)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .overlay(alignment: .topLeading) {
            if camera.preview != nil {
                Label(sharingStatus, systemImage: "video.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.black.opacity(0.74), in: Capsule())
                    .padding(compact ? 6 : 12)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .accessibilityIdentifier("voice.camera.status")
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: compact ? 12 : 20))
    }

    private var sharingStatus: String {
        guard camera.position != .unspecified else { return "Sharing" }
        return camera.position == .front ? "Sharing front camera" : "Sharing back camera"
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
                HStack(spacing: 12) {
                    Button {
                        if camera.running {
                            camera.stop()
                        } else {
                            chooseCamera = camera.hasTwoCameras
                            confirming = true
                        }
                    } label: {
                        Label(camera.running ? "Stop sharing" : "Share camera",
                              systemImage: camera.running ? "video.slash.fill" : "video")
                            .font(.body.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .accessibilityIdentifier("voice.camera.toggle")
                    .accessibilityHint(camera.running ? "Keeps the voice call connected." : "Review sharing before the camera starts.")
                    if camera.running && camera.canSwitch {
                        Button { start(camera.position == .front ? .back : .front) } label: {
                            Label("Flip camera", systemImage: "arrow.triangle.2.circlepath.camera")
                                .labelStyle(.iconOnly).frame(minWidth: 36, minHeight: 36)
                        }
                        .accessibilityLabel(camera.position == .front ? "Switch to back camera" : "Switch to front camera")
                        .accessibilityIdentifier("voice.camera.flip")
                    }
                }
                .buttonStyle(.bordered)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .tint(camera.running ? Color.primary : Color.gaiaAccentBlue)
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
                    Text(line.text)
                        .font(compact ? .subheadline : .body)
                        .foregroundStyle(line.isPreview ? VoiceDetailStyle.secondaryText : Color.primary)
                        .lineLimit(compact ? 2 : typeSize.isAccessibilitySize ? nil : 3)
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
