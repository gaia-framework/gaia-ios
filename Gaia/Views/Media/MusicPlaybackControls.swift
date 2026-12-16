import AVFoundation
import GaiaSDK
import SwiftUI

/// Streams a saved track on demand. Only the GAIA media ID survives a session or URL refresh.
struct MusicPlaybackControls: View {
    let id: String
    let name: String
    let service: MediaLibraryService
    var enabled = true
    var stopReadAloud: (() -> Void)?

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @StateObject private var playback = VoiceRecordingPlayer()
    @State private var loading: Task<Void, Never>?
    @State private var seekPosition: Double?
    @State private var paused = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                                                      : AnyLayout(HStackLayout(spacing: 12))
            layout {
                Button(action: toggle) {
                    Image(systemName: actionIcon)
                        .frame(minWidth: 32, minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.circle)
                .disabled(!enabled)
                .accessibilityLabel(actionLabel + ", " + String(name.prefix(120)))
                .accessibilityIdentifier("music.play")

                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(.subheadline.weight(.semibold)).lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                    if let player = playback.streamingPlayer {
                        timeline(player)
                    } else if playback.preparing {
                        ProgressView("Loading audio…")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if playback.error != nil {
                Label("Couldn’t play this audio. Tap Play to try again.", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .accessibilityElement(children: .combine)
            }
            if let notice = playback.notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
        }
        .onChange(of: id) { _, _ in stop() }
        .onChange(of: service.authorizationGeneration) { _, _ in stop() }
        .onChange(of: enabled) { _, value in if !value { stop() } }
        .onChange(of: scenePhase) { _, phase in if phase == .background { stop() } }
        .onReceive(ChatAudioInterruption.events) { _ in stop() }
        .onDisappear(perform: stop)
    }

    private var actionLabel: String {
        if playback.preparing { return "Cancel loading" }
        return playback.streamingPlayer == nil || paused ? "Play" : "Pause"
    }

    private var actionIcon: String {
        if playback.preparing { return "xmark" }
        return playback.streamingPlayer == nil || paused ? "play.fill" : "pause.fill"
    }

    private func timeline(_ player: AVPlayer) -> some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            if let duration = player.currentItem?.duration.seconds, duration.isFinite, duration > 0,
               duration <= 86_400 {
                let current = player.currentTime().seconds
                let elapsed = min(max(seekPosition ?? (current.isFinite ? current : 0), 0), duration)
                VStack(spacing: 2) {
                    Slider(
                        value: Binding(get: { elapsed }, set: { seekPosition = $0 }),
                        in: 0...duration,
                        onEditingChanged: { editing in
                            if !editing, let seekPosition {
                                player.seek(to: CMTime(seconds: seekPosition, preferredTimescale: 600))
                                self.seekPosition = nil
                            }
                        }
                    )
                    .accessibilityLabel("Track position")
                    .accessibilityValue("\(clock(elapsed)) of \(clock(duration))")
                    .accessibilityAdjustableAction { direction in
                        let offset: Double = direction == .increment ? 10 : -10
                        let target = min(max(elapsed + offset, 0), duration)
                        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
                    }
                    HStack {
                        Text(clock(elapsed))
                        Spacer()
                        Text(clock(duration))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                }
            } else {
                ProgressView("Loading audio…")
            }
        }
    }

    private func clock(_ seconds: Double) -> String {
        String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }

    private func toggle() {
        if playback.preparing {
            stop()
        } else if let player = playback.streamingPlayer {
            if paused {
                player.play()
            } else {
                player.pause()
            }
            paused.toggle()
        } else {
            loading?.cancel()
            stopReadAloud?()
            paused = false
            seekPosition = nil
            loading = Task { @MainActor in
                guard !Task.isCancelled else { return }
                await playback.play(id, service: service)
                if !Task.isCancelled { loading = nil }
            }
        }
    }

    private func stop() {
        loading?.cancel()
        loading = nil
        seekPosition = nil
        paused = false
        playback.stop()
    }
}
