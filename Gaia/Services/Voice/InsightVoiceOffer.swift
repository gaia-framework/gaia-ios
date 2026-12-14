import AVFoundation
import Combine
import GaiaSDK
import UIKit

extension Notification.Name {
    static let gaiaInsightPolicyChanged = Notification.Name("gaia.insights.policy.changed")
    static let gaiaInsightConversationChanged = Notification.Name("gaia.insights.conversation.changed")
}

/// One local, generic offer. Provider-direct sessions do not have a verified managed session binding.
@MainActor
final class InsightVoiceOffer {
    private let speech = AVSpeechSynthesizer()
    private var task: Task<Void, Never>?
    private var observers = Set<AnyCancellable>()
    private var authority: UUID?
    private var quietTicks = 0
    private var attempted = true
    private var withdraw: (() -> Void)?
    private var epoch = UUID()

    init() {
        speech.usesApplicationAudioSession = true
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
        guard chat.fresh == false, chat.assistantId == nil else { return }
        authority = OAuthCredentialState.shared.currentAuthority
        attempted = false
    }

    static func idle(_ state: LiveVoiceState) -> Bool {
        state.connection == .active && !state.muted && !state.outputMuted && !state.pendingText &&
            state.inputLevel < 0.025 && state.outputLevel < 0.025 &&
            state.sessionId?.isEmpty == false && state.conversationId?.isEmpty == false
    }

    private var privateRoute: Bool {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard outputs.count == 1, let port = outputs.first?.portType else { return false }
        return port == .headphones || port == .builtInReceiver
    }

    /// Called by the session's existing 250ms playback report loop.
    func tick(_ state: LiveVoiceState, services: ServiceBundle, onOffer: @escaping (Bool) -> Void) {
        guard let authority else { return }
        guard authority == OAuthCredentialState.shared.currentAuthority,
              UIApplication.shared.applicationState == .active else { stop(); return }
        guard Self.idle(state), privateRoute else { interrupt(); return }
        guard !attempted, let chatID = state.conversationId, let sessionID = state.sessionId else { return }
        guard state.duration <= 60 else { stop(); return }
        quietTicks += 1
        guard quietTicks >= 8 else { return }
        attempted = true
        let token = epoch
        task = Task { [weak self] in
            do {
                let prefs = try await services.insights.preferences()
                guard prefs.enabled, prefs.voice, !prefs.paused, !Task.isCancelled else { return }
                let chat = try await services.conversationService.fetchChat(chatId: chatID)
                guard chat.id == chatID, chat.fresh == false, chat.assistantId == nil, !Task.isCancelled else { return }
                let offer = try await services.insights.voiceOffer(conversationId: chatID, sessionId: sessionID)
                guard offer?.isEmpty == false, !Task.isCancelled else { return }
                // A withdrawal or deployment pause may have raced the reservation.
                async let status = services.insights.status()
                async let settings = services.insights.preferences()
                async let conversation = services.conversationService.fetchChat(chatId: chatID)
                let (health, current, latest) = try await (status, settings, conversation)
                guard let self, epoch == token, !Task.isCancelled, health.allowsVoice,
                      current.revision == prefs.revision, current.enabled, current.voice, !current.paused,
                      latest.id == chatID, latest.fresh == false, latest.assistantId == nil,
                      authority == OAuthCredentialState.shared.currentAuthority, privateRoute,
                      UIApplication.shared.applicationState == .active else { return }
                // Never synthesize arbitrary text supplied by an integration or server.
                let phrase = AVSpeechUtterance(string: "You have an update. Tap Review Insights to take a look.")
                phrase.voice = AVSpeechSynthesisVoice(language: "en-US")
                speech.speak(phrase)
                withdraw = { onOffer(false) }
                onOffer(true)
            } catch {
                // A failed or uncertain delivery stays in the inbox. Never replay it.
                return
            }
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
        authority = nil
        attempted = true
        speech.stopSpeaking(at: .immediate)
        withdraw?()
        withdraw = nil
    }
}
