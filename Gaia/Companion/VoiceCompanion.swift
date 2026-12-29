import GaiaSDK
import SwiftUI

struct VoiceCompanionToggle: View {
    @ObservedObject var manager: VoiceSessionManager
    var compact = false

    var body: some View {
        Group {
            if compact {
                if manager.showsCompanion {
                    toolbarButton.buttonStyle(.borderedProminent)
                } else {
                    toolbarButton
                }
            } else {
                Button(action: toggleCompanion) {
                    Label("AI Companion", systemImage: "sparkles")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(.cyan.opacity(manager.showsCompanion ? 0.15 : 0), in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(manager.showsCompanion ? Color.accentColor : Color.primary)
                .accessibilityValue(manager.showsCompanion ? "On" : "Off")
            }
        }
        .accessibilityIdentifier("companion.voice.toggle")
    }

    private var toolbarButton: some View {
        Button(manager.showsCompanion ? "Hide AI Companion" : "Show AI Companion",
               systemImage: "sparkles", action: toggleCompanion)
            .labelStyle(.iconOnly)
    }

    private func toggleCompanion() {
        manager.showsCompanion.toggle()
        if !manager.showsCompanion { manager.reactions.cancel(clear: true) }
    }
}

struct VoiceCompanion: View {
    @ObservedObject private var manager: VoiceSessionManager
    @ObservedObject private var center: CompanionCenter
    @ObservedObject private var director: CompanionDirector
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ready = false
    @State private var captionBoundary: Int?
    @State private var firstTypedIndex = 0
    @State private var captionDeadline: ContinuousClock.Instant?
    @State private var userTurn = 0
    @State private var pendingTyped: (id: String, deadline: ContinuousClock.Instant)?

    init(_ manager: VoiceSessionManager) {
        self.manager = manager
        self.center = manager.companion
        self.director = manager.reactions
    }

    private var state: LiveVoiceState { manager.liveState }
    private var motion: Bool {
        center.prefs.enabled && manager.showsCompanion && !reduceMotion && !center.prefs.still && scene == .active
    }

    private var frame: CompanionFrame {
        let speaking = manager.isAssistantSpeaking
        let raw: CGFloat = if speaking {
            manager.assistantAudioLevel
        } else if manager.isMuted { 0 } else { manager.smoothedAudioLevel }
        let level = raw.isFinite ? (min(1, max(0, Double(raw))) * 32).rounded() / 32 : 0
        // A quiet breath after a reply must not interrupt the remaining beats.
        let attending = !manager.isMuted && state.captions.last?.speaker != "assistant"
        let phase: CompanionFrame.Phase = if speaking {
            .speaking
        } else if attending { .attend } else { .idle }
        return CompanionFrame(phase: phase,
                              level: level, style: center.prefs.style, interrupt: state.playbackInterruptions &+ userTurn,
                              moodReset: state.epoch, direction: ready ? director.direction : nil, cueId: director.cue)
    }

    private var caption: VoiceCaption? {
        guard motion else { return nil }
        return state.captions.last { $0.speaker == "user" && state.acceptsCompanionCaption($0, after: captionBoundary) }
    }

    private var replyingTo: String? {
        guard let caption, let last = state.captions.last, last.speaker == "assistant",
              last.index > caption.index, state.acceptsCompanionCaption(last, after: captionBoundary) else { return nil }
        return caption.id
    }

    private var activity: CompanionWork? {
        guard let items = manager.liveSession?.tasks.items,
              let item = items.first(where: { $0.needsAttention }) ?? items.last else { return nil }
        return CompanionWork(id: item.id, conversation: item.recovery.conversationId, activity: .working)
            .updating(from: item.recovery)
    }

    private var session: String? {
        guard ready && motion && manager.usesLive && manager.isSessionCreated else { return nil }
        return state.sessionId
    }

    var body: some View {
        CompanionScene(frame: frame, still: !motion, ready: $ready)
            .onChange(of: state.epoch, initial: true) { _, _ in
                director.cancel()
                markCurrentTurn()
            }
            .onChange(of: state.playbackInterruptions) { _, _ in
                markCurrentTurn()
                director.cancel()
            }
            .onChange(of: center.prefs.personalize) { _, _ in
                markCurrentTurn()
                director.cancel(clear: true)
            }
            .onChange(of: motion) { _, active in
                markCurrentTurn()
                if !active { director.cancel(clear: true) }
            }
            .onChange(of: ready) { _, active in
                guard active else {
                    director.cancel()
                    captionDeadline = nil
                    return
                }
                if let pending = pendingTyped {
                    pendingTyped = nil
                    guard ContinuousClock.now < pending.deadline,
                          let input = state.typedInputs.last, input.messageId == pending.id else { return }
                    directTyped(input)
                } else if let deadline = captionDeadline {
                    captionDeadline = nil
                    if ContinuousClock.now < deadline { directCaption() }
                    else { captionBoundary = state.companionCaptionBoundary }
                }
            }
            .onChange(of: caption) { previous, latest in
                guard let latest else { return }
                if previous?.id != latest.id {
                    userTurn &+= 1
                    director.cancel()
                }
                pendingTyped = nil
                captionDeadline = ready ? nil : ContinuousClock.now + .milliseconds(2400)
                directCaption()
            }
            .onChange(of: replyingTo) { _, turn in
                if turn != nil { directCaption() }
            }
            .onChange(of: state.typedInputs.last) { _, input in
                guard motion, manager.usesLive, manager.isSessionCreated,
                      let input, state.typedInputs.count > firstTypedIndex, !input.text.isEmpty else { return }
                userTurn &+= 1
                director.cancel()
                captionBoundary = state.companionCaptionBoundary
                captionDeadline = nil
                // Keep only the id of the newest typed turn during WebKit startup.
                if ready { directTyped(input) }
                else { pendingTyped = (input.messageId, ContinuousClock.now + .milliseconds(2400)) }
            }
            .onChange(of: activity) { _, work in
                guard let session, let work else { return }
                director.direct(.voiceActivity(session: session, activity: work.activity),
                                key: "task:\(work.id):\(work.activity.rawValue)", center: center)
            }
            .onDisappear { director.cancel() }
    }

    private func markCurrentTurn() {
        captionBoundary = state.companionCaptionBoundary
        firstTypedIndex = state.typedInputs.count
        captionDeadline = nil
        pendingTyped = nil
    }

    private func directTyped(_ input: VoiceTypedInput) {
        guard let session, state.typedInputs.count > firstTypedIndex, !input.text.isEmpty else { return }
        director.direct(.voice(session: session, captions: [CompanionLine(speaker: .user, text: input.text)],
                               personalize: center.prefs.personalize), key: "typed:\(input.messageId)", center: center)
    }

    private func directCaption() {
        guard let session, let caption,
              let delay = state.companionDelay(for: caption, after: captionBoundary) else { return }
        let lines = state.captions.filter {
            (!$0.partial || $0.id == caption.id) && state.acceptsCompanionCaption($0, after: captionBoundary) && $0.index <= caption.index
        }.suffix(4).compactMap { row -> CompanionLine? in
            guard let speaker = CompanionLine.Speaker(rawValue: row.speaker) else { return nil }
            return CompanionLine(speaker: speaker, text: row.text)
        }
        director.direct(.voice(session: session, captions: lines, personalize: center.prefs.personalize),
                        key: "voice:\(state.epoch):\(caption.id)", center: center, delay: delay)
    }
}
