import GaiaSDK
import AVFoundation
import Combine
import Foundation

/// The existing call views observe one service. Provider-specific event and audio behavior stays below it.
@MainActor final class VoiceSessionManager: ObservableObject {
    @Published private(set) var catalog: VoiceModelCatalog = .idle
    @Published private(set) var selectedModelId = ""
    @Published var selectedVoice = ""
    @Published var toolHandling: LiveToolHandling = .automatic
    @Published private(set) var liveState = LiveVoiceState()
    @Published private(set) var isPreparing = false
    @Published private var realtimeConversationId: String?
    private var realtimePolicy: VoiceConversationPolicy?
    @Published private var preparationError = false
    @Published private(set) var usesLive = false
    @Published var showsCompanion = false
    var companion: CompanionCenter { services.voiceService.companion }
    let reactions = CompanionDirector()
    private(set) var liveSession: LiveVoiceSession?
    private let legacy = WebSocketManager()
    private let services: ServiceBundle
    private var observation: AnyCancellable?
    private var liveObservation: AnyCancellable?
    private var sessionEnding: AnyCancellable?
    private var preparation: Task<Void, Never>?
    private var requestedConversationId: String?
    private var generation = UUID()
    private var catalogGeneration = UUID()
    private var appliedDefaults: [String?]?
    private static weak var active: VoiceSessionManager?
    static var hasActiveCall: Bool { active?.isConnected == true }

    var anotherCallInProgress: Bool {
        guard let active = Self.active, active !== self else { return false }
        return active.isConnected || active.isReconnecting
    }

    init(services: ServiceBundle) {
        self.services = services
        legacy.authorizationFactory = services.voiceService.authorizationFactory
        observation = legacy.objectWillChange.receive(on: RunLoop.main).sink { [weak self] in
            guard let self else { return }
            // A recoverable transport failure still belongs to the ongoing call.
            if !usesLive, !isPreparing, legacy.connectionError, !legacy.isConnected, !legacy.isReconnecting {
                companion.release(self)
            }
            objectWillChange.send()
        }
        // Auth posts this application event on MainActor before revocation starts.
        sessionEnding = NotificationCenter.default.publisher(for: .gaiaSessionEnding).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.dispose() }
        }
    }

    var models: [VoiceModel] { catalog.models }
    var model: VoiceModel? { models.first { $0.id == selectedModelId && $0.canStartCall } }
    var isConnected: Bool { isPreparing || (usesLive ? [.connecting, .active, .recovering, .closing].contains(liveState.connection) : legacy.isConnected) }
    var presentedConversationId: String? {
        guard (isConnected || isReconnecting), !isDisconnecting, !connectionError else { return nil }
        return usesLive ? liveState.conversationId : realtimeConversationId
    }
    var isSessionCreated: Bool { usesLive ? liveState.connection == .active : legacy.isSessionCreated }
    var canMinimize: Bool { usesLive && liveState.canMinimize && !isDisconnecting }
    var isDisconnecting: Bool { usesLive ? liveState.connection == .closing : legacy.isDisconnecting }
    var isReconnecting: Bool { usesLive ? liveState.connection == .recovering : legacy.isReconnecting }
    var isAssistantSpeaking: Bool { usesLive ? liveState.outputLevel > 0.03 : legacy.isAssistantSpeaking }
    var offersInsights: Bool { usesLive && liveState.connection == .active && liveState.offeredInsight }
    var assistantAudioLevel: CGFloat { usesLive ? CGFloat(liveState.outputLevel) : legacy.assistantAudioLevel }
    var audioLevel: CGFloat { usesLive ? CGFloat(liveState.inputLevel) : legacy.audioLevel }
    var smoothedAudioLevel: CGFloat { usesLive ? CGFloat(liveState.inputLevel) : legacy.smoothedAudioLevel }
    var callDuration: TimeInterval { usesLive ? liveState.duration : legacy.callDuration }
    var connectionError: Bool {
        get { preparationError || (usesLive ? liveState.connection == .failed : legacy.connectionError) }
        set { preparationError = newValue; if !usesLive { legacy.connectionError = newValue } }
    }
    var isMuted: Bool {
        get { usesLive ? liveState.muted : legacy.isMuted }
        set { if usesLive { liveSession?.setMuted(newValue) } else { legacy.isMuted = newValue } }
    }

    func loadModels(provider: String, legacyModel: String?, voice: String, force: Bool = false,
                    preferredLiveModel: String? = nil, preferredLiveVoice: String = "") async throws {
        let defaults: [String?] = [provider, legacyModel, voice, preferredLiveModel, preferredLiveVoice]
        let useNewDefault = appliedDefaults != defaults
        guard !isConnected, !isReconnecting, force || connectionError || model == nil || useNewDefault else { return }
        let expected = UUID()
        catalogGeneration = expected
        catalog = .loading
        do {
            let available = try await services.voiceService.models()
            try Task.checkCancellation()
            guard catalogGeneration == expected else { return }
            catalog = .loaded(available)
        } catch {
            guard catalogGeneration == expected else { return }
            catalog = Task.isCancelled ? .idle : .failed
            throw error
        }
        if useNewDefault {
            appliedDefaults = defaults
            selectedModelId = ""
            selectedVoice = ""
            toolHandling = .automatic
        }
        // Keep the previous identity through an empty or disabled catalog. A later
        // retry must not silently move an explicit choice to a different provider.
        guard let selected = VoiceModel.selectedForCall(
            in: models, retaining: selectedModelId, provider: provider, legacyModel: legacyModel,
            preferredLive: preferredLiveModel
        ) else { return }
        let defaultVoice = selected.isLive ? preferredLiveVoice : voice
        let preferred = selectedModelId.isEmpty ? defaultVoice : selectedVoice
        selectedModelId = selected.id
        selectedVoice = selected.callVoice(preferred: preferred)
    }

    func selectModel(_ id: String) {
        guard !isConnected, let model = models.first(where: { $0.id == id && $0.canStartCall }) else { return }
        if selectedModelId != id { toolHandling = .automatic }
        selectedModelId = id
        selectedVoice = model.callVoice(preferred: selectedVoice)
    }

    func start(conversationId: String?, reasoningModel: String, instructions: String?, toolNames: [String]?,
               delegation: DelegationSettings? = nil, voiceInstructions: String? = nil, handlers: RealtimeChatEventHandlers) {
        guard !isConnected, let model, model.voices.contains(where: { $0.id == selectedVoice }) else { return }
        VoiceRecordingPlayer.stopCurrent()
        AudioService.shared.stopAudio()
        Self.active?.disconnect()
        // A previous session's disposal can publish a final .closed. Detach it
        // before giving this manager ownership of the next call.
        liveObservation = nil
        liveSession?.dispose()
        liveSession = nil
        Self.active = self
        requestedConversationId = conversationId
        companion.presenting(self)
        showsCompanion = companion.prefs.enabled && companion.prefs.auto
        reactions.cancel(clear: true)
        generation = UUID()
        let expected = generation
        realtimeConversationId = nil
        realtimePolicy = nil
        preparationError = false
        usesLive = model.isLive
        if model.isLive {
            let session = LiveVoiceSession(services: services)
            liveSession = session
            // start resets the transport through .closed before setting .connecting.
            // @Published replays the current state synchronously when we subscribe.
            session.start(VoiceCallConfiguration(model: model, voice: selectedVoice, conversationId: conversationId,
                reasoningModel: reasoningModel, instructions: instructions, toolNames: toolNames,
                voiceInstructions: voiceInstructions?.isEmpty == false ? voiceInstructions : nil, delegation: delegation,
                toolHandling: toolHandling))
            liveObservation = session.$state.sink { [weak self, weak session] state in
                guard let self, let session, self.liveSession === session else { return }
                self.liveState = state
                if state.connection == .closed || state.connection == .failed {
                    self.companion.release(self)
                }
            }
            return
        }
        isPreparing = true
        let voice = selectedVoice
        preparation = Task {
            defer {
                if generation == expected {
                    isPreparing = false
                    if preparationError { companion.release(self) }
                }
            }
            do {
                let permitted = await withCheckedContinuation { completion in
                    AVAudioSession.sharedInstance().requestRecordPermission { completion.resume(returning: $0) }
                }
                guard generation == expected, !Task.isCancelled else { return }
                guard permitted else { preparationError = true; return }
                let conversation: Chat
                if let id = conversationId { conversation = try await services.conversationService.fetchChat(chatId: id) }
                else { conversation = try await services.conversationService.createConversation(title: "Voice conversation", model: reasoningModel) }
                guard generation == expected, !Task.isCancelled else { return }
                guard conversationId == nil || conversationId == conversation.id else { throw NetworkError.invalidResponse }
                let request = try services.voiceService.makeWebSocketRequest(model: model, conversationId: conversation.id)
                realtimePolicy = VoiceConversationPolicy(conversation)
                realtimeConversationId = conversation.id
                legacy.connect(with: request, configuration: RealtimeSessionClientConfiguration(instructions: instructions,
                    toolNames: ActivityCallPolicy.selected(toolNames, fresh: conversation.fresh),
                    voice: voice, model: model.providerModel), chatEventHandlers: handlers)
            } catch { if generation == expected && !Task.isCancelled { preparationError = true } }
        }
    }

    /// An open provider session may already have context that is no longer authorized.
    static func recheckPolicy(for summary: Chat) {
        guard let manager = active, manager.owns(summary.id) else { return }
        let policy = manager.usesLive ? manager.liveSession?.conversationPolicy : manager.realtimePolicy
        if policy?.changed(in: summary) == true { manager.dispose() }
    }

    static func policyChanging(in id: String) {
        guard let manager = active, manager.owns(id) else { return }
        manager.dispose()
    }

    private func owns(_ id: String) -> Bool {
        let resolvedId = usesLive ? liveState.conversationId : realtimeConversationId
        return (resolvedId ?? requestedConversationId) == id
    }

    func disconnectIfDeleted(_ id: String) {
        // The chat is known before a permission prompt or session startup completes.
        guard owns(id) else { return }
        disconnect()
    }

    func disconnect() {
        companion.release(self)
        generation = UUID()
        preparation?.cancel()
        preparation = nil
        requestedConversationId = nil
        realtimeConversationId = nil
        realtimePolicy = nil
        isPreparing = false
        if usesLive { liveSession?.end() } else { legacy.disconnect() }
        if Self.active === self { Self.active = nil }
    }

    func sendRealtimeToolApprovalDecision(approvalRequestId: String, decision: RunApprovalDecisionInFlight,
                                         completion: @escaping (Error?) -> Void) {
        guard !usesLive else { completion(VoiceProtocolError.incompatible); return }
        legacy.sendRealtimeToolApprovalDecision(approvalRequestId: approvalRequestId, decision: decision, completion: completion)
    }

    func dispose() {
        disconnect()
        catalogGeneration = UUID()
        if catalog.isLoading { catalog = .idle }
        liveSession?.dispose()
        liveObservation = nil
        liveState = LiveVoiceState()
    }
}
