import SwiftUI

/// One quiet footer for text replies and persisted call messages.
struct ChatMessageActions: View {
    let message: ChatMessage
    var voice: VoiceService?
    var media: MediaLibraryService?
    var playbackAllowed = true
    var readAloudIsPlaying = false
    var readAloudIsPreparing = false
    var onReadAloud: () -> Void
    var onStopReadAloud: (() -> Void)?
    var onChooseReadAloudVoice: (() -> Void)? = nil
    var onVoiceHistory: ((String) -> Void)?
    var inspectRun: (() -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var sourceCount: Int = 0
    var onViewSources: (() -> Void)? = nil
    @StateObject private var player = VoiceRecordingPlayer()
    @State private var copied = false
    @State private var selectingText = false

    private var hasText: Bool { !message.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var loading: Bool { player.preparing || readAloudIsPreparing }
    private var playing: Bool { player.mediaId != nil || readAloudIsPlaying }
    private var replayLabel: String {
        if loading { return "Cancel loading" }
        if playing { return "Stop playback" }
        if case .speech = message.messageAudioSource { return "Read Aloud" }
        return "Play original call audio"
    }
    private var offersAudio: Bool {
        switch message.messageAudioSource {
        case .none: return false
        case .speech: return onStopReadAloud != nil
        default: return true
        }
    }
    private var audioAvailable: Bool {
        switch message.messageAudioSource {
        case .saved: return media != nil
        case .original(_, let entryId): return entryId != nil && voice != nil && media != nil
        case .speech: return onStopReadAloud != nil
        case .none: return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            let layout = dynamicTypeSize.isAccessibilitySize && hasText
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                : AnyLayout(HStackLayout(spacing: 2))
            layout {
                HStack(spacing: 2) {
                    if hasText {
                        Button {
                            UIPasteboard.general.string = message.message
                            copied = true
                            Task {
                                try? await Task.sleep(for: .seconds(2))
                                copied = false
                            }
                        } label: {
                            Label(copied ? "Copied" : "Copy message", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .accessibilityIdentifier("chat.message.copy")
                    }
                    if offersAudio {
                        Button(action: toggleAudio) {
                            let playbackSymbol: String = if loading {
                                "xmark"
                            } else if playing { "stop.fill" } else { "speaker.wave.2" }
                            Label(replayLabel, systemImage: playbackSymbol)
                        }
                        .foregroundStyle(playing || loading ? Color.accentColor : Color.secondary)
                        .disabled(!playbackAllowed || !audioAvailable)
                        .accessibilityHint(audioAvailable ? "" : "Open Call details in More to find available recordings.")
                        .accessibilityIdentifier("chat.message.audio")
                    }
                    Menu {
                        if let inspectRun {
                            Button("Inspect run", systemImage: "chart.bar.xaxis", action: inspectRun)
                                .accessibilityIdentifier("chat.message.inspect")
                        }
                        if let onViewSources {
                            Button("View sources", systemImage: "link", action: onViewSources)
                        }
                        if hasText {
                            Button("Select text", systemImage: "text.cursor") { selectingText = true }
                            ShareLink(item: message.message) { Label("Share message", systemImage: "square.and.arrow.up") }
                        }
                        if message.messageAudioSource == .speech, let onChooseReadAloudVoice {
                            Button("Choose Read Aloud voice", systemImage: "waveform") { onChooseReadAloudVoice() }
                                .disabled(!playbackAllowed)
                        }
                        if let sessionId = message.voiceSessionId, let onVoiceHistory {
                            Button("Call details", systemImage: "phone.badge.waveform") { onVoiceHistory(sessionId) }
                                .disabled(!playbackAllowed)
                        }
                    } label: {
                        Label("More message actions", systemImage: "ellipsis")
                    }
                    .accessibilityIdentifier("chat.message.more")
                }

                if let onViewSources {
                    Button(action: onViewSources) {
                        HStack(spacing: 5) {
                            Image(systemName: "link")
                            Text("Sources")
                            Text(sourceCount, format: .number)
                                .monospacedDigit()
                        }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 8)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Sources")
                    .accessibilityValue(Text(sourceCount, format: .number))
                    .accessibilityIdentifier("chat.message.sources")
                }
            }
            .labelStyle(.iconOnly)
            .font(.system(size: 16))
            .buttonStyle(MessageActionButtonStyle())
            .foregroundStyle(.secondary)
            if let error = player.error { Text(error).font(.caption).foregroundStyle(.red) }
            else if let notice = player.notice, notice != "Original audio", notice != "Original audio · Partial coverage" {
                Text(notice).font(.caption).foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $selectingText) {
            NavigationStack {
                SelectableMessageText(text: message.message)
                    .navigationTitle("Select text").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { selectingText = false } } }
            }
        }
        .onChange(of: playbackAllowed) { _, allowed in
            if !allowed {
                player.stop()
                if readAloudIsPlaying || readAloudIsPreparing { onStopReadAloud?() }
            }
        }
        .onDisappear { player.stop() }
    }

    private func toggleAudio() {
        if loading || playing {
            player.stop()
            if readAloudIsPlaying || readAloudIsPreparing { onStopReadAloud?() }
            return
        }
        guard playbackAllowed, !VoiceSessionManager.hasActiveCall else { return }
        switch message.messageAudioSource {
        case .saved(let mediaId):
            onStopReadAloud?()
            if let media { Task { await player.play(mediaId, service: media) } }
        case .original(let sessionId, let entryId):
            onStopReadAloud?()
            if let entryId, let voice, let media {
                player.playEntry(sessionId: sessionId, entryId: entryId, voice: voice, media: media)
            }
        case .speech: onReadAloud()
        case .none: break
        }
    }
}

private struct MessageActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .background(configuration.isPressed ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Native selection handles let readers copy any portion without fighting a message context menu.
private struct SelectableMessageText: UIViewRepresentable {
    let text: String
    func makeUIView(context _: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        view.accessibilityIdentifier = "chat.message.selectText"
        return view
    }
    func updateUIView(_ view: UITextView, context _: Context) {
        guard view.text != text else { return }
        view.text = text
        view.font = .preferredFont(forTextStyle: .body)
        view.textColor = .label
        view.backgroundColor = .systemBackground
    }
}

struct SavedVoiceAudio: View {
    let mediaId: String
    let service: MediaLibraryService
    var enabled = true
    let name: String
    var stopReadAloud: (() -> Void)?
    @StateObject private var player = VoiceRecordingPlayer()
    @State private var loading: Task<Void, Never>?

    private var action: String {
        if player.preparing { return "Cancel loading" }
        return player.mediaId == mediaId ? "Stop playback" : "Play saved audio"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: toggle) {
                let playbackSymbol: String = if player.preparing {
                    "xmark"
                } else if player.mediaId == nil { "play.fill" } else { "stop.fill" }
                Label(action, systemImage: playbackSymbol)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(!enabled)
            .accessibilityLabel(action + ", " + name)
            .accessibilityIdentifier("chat.audio.play")
            if let error = player.error { Text(error).font(.caption).foregroundStyle(.red) }
            if let notice = player.notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
        }
        .onChange(of: enabled) { _, value in if !value { stop() } }
        .onChange(of: mediaId) { _, _ in stop() }
        .onReceive(ChatAudioInterruption.events) { _ in
            if player.mediaId != nil || loading != nil { stop() }
        }
        .onDisappear(perform: stop)
    }

    private func toggle() {
        guard player.mediaId == nil else { stop(); return }
        loading?.cancel()
        stopReadAloud?()
        loading = Task { @MainActor in
            guard !Task.isCancelled else { return }
            await player.play(mediaId, service: service)
            if !Task.isCancelled { loading = nil }
        }
    }

    private func stop() {
        loading?.cancel()
        loading = nil
        player.stop()
    }
}
