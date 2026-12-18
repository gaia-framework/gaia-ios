import AVFoundation
import Combine
import GaiaSDK
import UIKit

extension Notification.Name {
    static let gaiaInsightPolicyChanged = Notification.Name("gaia.insights.policy.changed")
    static let gaiaInsightConversationChanged = Notification.Name("gaia.insights.conversation.changed")
}

/// Matches one new caller turn after a local prompt. A grammatical fragment, an older
/// caption, an uncertain attribution or a second caller turn can never authorize speech.
struct InsightBriefingTurn {
    private let boundary: Int?
    private var caller: VoiceCaption?
    private var assistant: VoiceCaption?
    private(set) var started = false
    private(set) var cancelled = false

    init(after boundary: Int?) { self.boundary = boundary }

    private static let approvals = ["yes go ahead", "yeah go ahead", "yes read my briefing", "read my briefing",
                                    "read the briefing", "yes read it", "yes please read it", "play my briefing"]
    private static let refusals = ["no", "no thanks", "not now", "no thank you"]

    var hasReply: Bool { assistant != nil }

    private var words: String {
        guard let caller, !caller.text.contains("?") else { return "" }
        return caller.text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    var decision: InsightVoiceBriefing.Answer? {
        guard !cancelled, hasReply else { return nil }
        let phrase = words
        if Self.approvals.contains(phrase) { return .accept }
        if Self.refusals.contains(phrase) { return .decline }
        return nil
    }

    private var awaitingFragment: Bool {
        let phrase = words
        guard caller?.partial == true, !phrase.isEmpty else { return false }
        return (Self.approvals + Self.refusals).contains { $0.hasPrefix(phrase) }
    }

    mutating func observe(_ caption: VoiceCaption, in state: LiveVoiceState) {
        guard !cancelled, state.acceptsCompanionCaption(caption, after: boundary) else {
            cancelled = true
            return
        }
        started = true
        if caption.speaker == "user", self.continues(caption, after: caller) {
            // A provider can extend the same incomplete caller entry after the
            // assistant starts. A change to an already complete decision fails closed.
            let prior = decision
            caller = caption
            if let prior, decision != prior { cancelled = true }
        } else if caption.speaker == "assistant", let caller, caption.index > caller.index,
                  self.continues(caption, after: assistant) {
            assistant = caption
        } else {
            cancelled = true
        }
        if hasReply, decision == nil, !awaitingFragment { cancelled = true }
    }

    private func continues(_ caption: VoiceCaption, after previous: VoiceCaption?) -> Bool {
        guard let previous else { return true }
        return previous.partial && caption.id == previous.id && caption.index == previous.index &&
            caption.messageId == previous.messageId && caption.revision > previous.revision &&
            caption.text.hasPrefix(previous.text)
    }
}

@MainActor
protocol InsightSpeechOutput: AnyObject {
    var privateRoute: Bool { get }
    func speak(_ text: String, finished: @escaping @MainActor () -> Void)
    func stop()
}

@MainActor
private final class PrivateInsightSpeech: NSObject, InsightSpeechOutput, AVSpeechSynthesizerDelegate {
    private let speech = AVSpeechSynthesizer()
    private var current: AVSpeechUtterance?
    private var completion: (@MainActor () -> Void)?

    override init() {
        super.init()
        speech.usesApplicationAudioSession = true
        speech.delegate = self
    }

    var privateRoute: Bool {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard outputs.count == 1, let port = outputs.first?.portType else { return false }
        return port == .headphones || port == .builtInReceiver
    }

    func speak(_ text: String, finished: @escaping @MainActor () -> Void) {
        guard privateRoute else { return }
        let phrase = AVSpeechUtterance(string: text)
        phrase.voice = AVSpeechSynthesisVoice(language: "en-US")
        completion = finished
        current = phrase
        speech.speak(phrase)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, let current, id == ObjectIdentifier(current) else { return }
            let finished = completion
            self.current = nil
            completion = nil
            finished?()
        }
    }

    func stop() {
        current = nil
        completion = nil
        speech.stopSpeaking(at: .immediate)
    }
}

/// Provider-direct sessions lack the managed session binding. A regular managed call
/// can claim one offer, then disclose details only after the prompt finishes and the owner agrees.
@MainActor
final class InsightVoiceOffer {
    struct Source {
        let insights: InsightsClient
        let conversationService: any VoiceConversationServing
    }

    private struct Call {
        let conversation: String
        let session: String
        let revision: Int
        let expires: ContinuousClock.Instant
        let services: Source
    }

    private let speech: any InsightSpeechOutput
    private let now: @MainActor () -> ContinuousClock.Instant
    private var quietUntil: ContinuousClock.Instant?
    private var task: Task<Void, Never>?
    private var observers = Set<AnyCancellable>()
    private var authority: UUID?
    private var quietTicks = 0
    private var attempted = true
    private var display: ((Bool, Int?) -> Void)?
    private var epoch = UUID()
    private var pending: InsightVoiceBriefing?
    private var call: Call?
    private var turn: InsightBriefingTurn?
    private var callerSpoke = false
    private var boundary: Int?
    private var current: LiveVoiceState?

    init(output: (any InsightSpeechOutput)? = nil, now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }) {
        self.now = now
        speech = output ?? PrivateInsightSpeech()
        for notification in [UIApplication.willResignActiveNotification, AVAudioSession.interruptionNotification,
                             .gaiaSessionEnding, .gaiaInsightPolicyChanged] {
            NotificationCenter.default.publisher(for: notification)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.stop() }
                .store(in: &observers)
        }
        for notification in [AVAudioSession.routeChangeNotification, .gaiaInsightConversationChanged] {
            NotificationCenter.default.publisher(for: notification)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.interrupt() }
                .store(in: &observers)
        }
    }

    func prepare(for chat: Chat) {
        stop()
        guard chat.allowsWorkOffers, chat.assistantId == nil else { return }
        authority = OAuthCredentialState.shared.currentAuthority
        attempted = false
    }

    private static func connected(_ state: LiveVoiceState) -> Bool {
        state.connection == .active && !state.muted && !state.outputMuted && !state.pendingText &&
            state.sessionId?.isEmpty == false && state.conversationId?.isEmpty == false
    }

    static func idle(_ state: LiveVoiceState) -> Bool {
        connected(state) && state.inputLevel < 0.025 && state.outputLevel < 0.025
    }

    private var authorized: Bool {
        guard let authority else { return false }
        return authority == OAuthCredentialState.shared.currentAuthority &&
            UIApplication.shared.applicationState == .active && speech.privateRoute
    }

    private func active(_ call: Call) -> Bool {
        guard let current, current.sessionId == call.session, current.conversationId == call.conversation else { return false }
        return authorized && Self.idle(current) && now() < call.expires
    }

    /// Called by the session's existing 250ms playback report loop.
    func tick(_ state: LiveVoiceState, services: ServiceBundle, onOffer: @escaping (Bool, Int?) -> Void) {
        tick(state, source: Source(insights: services.insights, conversationService: services.conversationService), onOffer: onOffer)
    }

    func tick(_ state: LiveVoiceState, source: Source, onOffer: @escaping (Bool, Int?) -> Void) {
        guard authority != nil else { return }
        guard authorized, Self.connected(state) else { interrupt(); return }
        current = state
        if let call, pending != nil, now() >= call.expires { stop(); return }
        if turn != nil {
            waitForAnswer(state)
            return
        }
        guard Self.idle(state) else { interrupt(); return }
        guard !attempted, let chatID = state.conversationId, let sessionID = state.sessionId else { return }
        guard state.duration <= 60 else { stop(); return }
        quietTicks += 1
        guard quietTicks >= 8 else { return }
        attempted = true
        display = onOffer
        boundary = state.companionCaptionBoundary
        let token = epoch
        task = Task { [weak self] in
            do {
                try await self?.claim(chatID, sessionID, source, token)
            } catch {
                if self?.epoch == token { self?.stop() }
            }
        }
    }

    private func claim(_ chatID: String, _ sessionID: String, _ services: Source, _ token: UUID) async throws {
        defer {
            // Discard transcript snapshots and callbacks after an ineligible or empty claim.
            if epoch == token, self.call == nil { stop() }
        }
        let prefs = try await services.insights.preferences()
        guard prefs.enabled, prefs.voice, !prefs.paused, prefs.shadow != true, epoch == token else { return }
        let call = Call(conversation: chatID, session: sessionID, revision: prefs.revision,
                        expires: now().advanced(by: .seconds(60)), services: services)
        let chat = try await services.conversationService.fetchChat(chatId: chatID)
        guard chat.id == chatID, chat.allowsWorkOffers, chat.assistantId == nil, epoch == token else { return }
        guard active(call), epoch == token, !Task.isCancelled else { return }
        let offer = try await services.insights.callOffer(conversationId: chatID, sessionId: sessionID, spokenBriefings: true)
        guard let offer, try await authorized(call), epoch == token else { return }
        self.call = call
        if case .briefing(let context) = offer { pending = context }
        speech.speak(offer.prompt) { [weak self] in
            guard let self, epoch == token, active(call) else { return }
            quietTicks = 0
            callerSpoke = false
            if pending != nil { turn = .init(after: boundary) }
            display?(true, pending?.count)
        }
    }

    private func authorized(_ call: Call) async throws -> Bool {
        guard active(call), !Task.isCancelled else { return false }
        async let health = call.services.insights.status()
        async let settings = call.services.insights.preferences()
        async let conversation = call.services.conversationService.fetchChat(chatId: call.conversation)
        let (status, prefs, latest) = try await (health, settings, conversation)
        guard status.allowsVoice, prefs.revision == call.revision, prefs.enabled, prefs.voice,
              !prefs.paused, prefs.shadow != true, latest.id == call.conversation,
              latest.allowsWorkOffers, latest.assistantId == nil else { return false }
        return active(call) && !Task.isCancelled
    }

    func caption(_ caption: VoiceCaption, in state: LiveVoiceState) {
        guard turn != nil, callerSpoke, let call, call.session == state.sessionId,
              call.conversation == state.conversationId else { interrupt(); return }
        restartAnswerDelay()
        turn?.observe(caption, in: state)
        if turn?.cancelled == true { stop() }
    }

    func outputStarted() {
        if turn?.started == true { restartAnswerDelay() } else { interrupt() }
    }

    private func restartAnswerDelay() {
        // The first audio poll can arrive immediately after a late caption fragment.
        // Require both eight quiet samples and two full seconds since the last activity.
        quietTicks = 0
        quietUntil = now().advanced(by: .seconds(2))
    }

    private func waitForAnswer(_ state: LiveVoiceState) {
        if !Self.idle(state) {
            if state.inputLevel >= 0.025 {
                if turn?.hasReply == true { stop(); return }
                callerSpoke = true
            }
            restartAnswerDelay()
            return
        }
        guard turn?.hasReply == true, let quietUntil else { return }
        quietTicks += 1
        guard quietTicks >= 8, now() >= quietUntil else { return }
        guard let decision = turn?.decision else { stop(); return }
        answer(accept: decision == .accept, state: state)
    }

    func answer(accept: Bool, state: LiveVoiceState) {
        guard turn != nil, let pending, let call else { return }
        current = state
        guard active(call) else { stop(); return }
        turn = nil
        self.pending = nil
        display?(false, nil)
        let token = epoch
        task = Task { [weak self] in
            guard let self, epoch == token else { return }
            do {
                let details = try await call.services.insights.answerBriefing(pending, answer: accept ? .accept : .decline)
                if accept, let details, epoch == token, try await authorized(call), epoch == token {
                    speech.speak(details) { [weak self] in
                        if self?.epoch == token { self?.stop() }
                    }
                    return
                }
            } catch {
                // A withdrawal or an uncertain delivery leaves the items in the inbox. Never retry.
            }
            if epoch == token { stop() }
        }
    }

    func interrupt() {
        guard authority != nil else { return }
        quietTicks = 0
        if attempted { stop() }
    }

    func stop() {
        epoch = UUID()
        task?.cancel()
        task = nil
        quietTicks = 0
        quietUntil = nil
        authority = nil
        attempted = true
        pending = nil
        call = nil
        current = nil
        turn = nil
        speech.stop()
        display?(false, nil)
        display = nil
    }
}
