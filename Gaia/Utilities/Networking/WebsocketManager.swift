import GaiaSDK
import Foundation
import AVFoundation
import Combine
import UIKit

struct RealtimeSessionClientConfiguration: Sendable {
    let instructions: String?
    let toolNames: [String]?
    let voice: String?
    let model: String?

    init(instructions: String?, toolNames: [String]?, voice: String?, model: String? = nil) {
        self.instructions = instructions
        self.toolNames = toolNames
        self.voice = voice
        self.model = model
    }
}

struct RealtimeChatEventHandlers {
    var onSpeechStarted: () -> Void = { /* Ignore events until a listener is attached. */ }
    var onUserTranscriptCompleted: (_ transcript: String, _ itemId: String?) -> Void = { _, _ in /* Ignore events until a listener is attached. */ }
    var onMessageTextDelta: (_ delta: String, _ contentItemId: String?) -> Void = { _, _ in /* Ignore events until a listener is attached. */ }
    var onIntermediateTextDelta: (_ delta: String, _ contentItemId: String?) -> Void = { _, _ in /* Ignore events until a listener is attached. */ }
    var onIntermediateCompleted: (_ contentItems: [MessageContentItem]) -> Void = { _ in /* Ignore events until a listener is attached. */ }
    var onToolInvocationUpdated: (_ contentItem: MessageContentItem) -> Void = { _ in /* Ignore events until a listener is attached. */ }
    var onMessageCompleted: (_ messageId: String?, _ contentItems: [MessageContentItem]) -> Void = { _, _ in /* Ignore events until a listener is attached. */ }
    var onRealtimeItemAdded: (_ role: String, _ metadata: RealtimeTimelineMetadata) -> Void = { _, _ in /* Ignore events until a listener is attached. */ }
    var onRealtimeMessageDelta: (_ text: String, _ role: String, _ contentType: String, _ metadata: RealtimeTimelineMetadata) -> Void = { _, _, _, _ in /* Ignore events until a listener is attached. */ }
    var onRealtimeContentItemUpdated: (_ role: String, _ text: String?, _ contentItem: MessageContentItem?, _ metadata: RealtimeTimelineMetadata) -> Void = { _, _, _, _ in /* Ignore events until a listener is attached. */ }
    var onRealtimeMessageCompleted: (_ role: String, _ messageId: String?, _ sequence: Int?, _ contentItems: [MessageContentItem], _ metadata: RealtimeTimelineMetadata) -> Void = { _, _, _, _, _ in /* Ignore events until a listener is attached. */ }
    var onRealtimeItemInterrupted: (_ metadata: RealtimeTimelineMetadata) -> Void = { _ in /* Ignore events until a listener is attached. */ }
    var onRealtimeItemRemoved: (_ metadata: RealtimeTimelineMetadata) -> Void = { _ in /* Ignore events until a listener is attached. */ }
    var onSavedConversationSources: (String?, [ConversationSource]?) -> Void = { _, _ in /* Ignore events until a listener is attached. */ }
    var onSavedMessageSources: (_ messageId: String?, _ sources: MessageWebSources?) -> Void = { _, _ in /* Ignore events until a listener is attached. */ }
}

private struct RealtimeConfigureEnvelope: Encodable {
    struct Payload: Encodable {
        struct Tool: Encodable {
            let name: String
        }

        let useAudio: Bool
        let instructions: String?
        let tools: [Tool]?
        let voice: String?
        let model: String?
    }

    let type = "realtime.configure"
    let payload: Payload
}

class WebSocketManager: GaiaWebSocketDelegate, ObservableObject, @unchecked Sendable {
    private var webSocketTask: URLSessionWebSocketTask?
    var authorizationFactory: WebSocketAuthorizationFactory?
    private var authorization: WebSocketAuthorization?
    private var authorizationIdentity: UUID?
    private lazy var urlSession: URLSession = {
        let configuration = ServerProfile.isSelectable ? GaiaNetworkSession.isolatedConfiguration : .default
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()
    @Published var isConnected: Bool = false
    @Published var isSessionCreated: Bool = false
    @Published var transcript: String = ""
    @Published var callDuration: TimeInterval = 0
    @Published var connectionError: Bool = false
    @Published var isReconnecting: Bool = false
    @Published var isMuted: Bool = false
    @Published var isDisconnecting: Bool = false
    @Published var isAssistantSpeaking: Bool = false
    @Published var assistantAudioLevel: CGFloat = 0.0
    
    @Published var audioLevel: CGFloat = 0.0 // Current Audio Level (mic)
    @Published var smoothedAudioLevel: CGFloat = 0.0 // Smoothed Audio Level (mic)
    private let smoothingFactor: CGFloat = 0.3 // Adjust between 0 and 1 for smoothing
    
    private var callTimer: DispatchSourceTimer?
    private var reconnectionAttempts: Int = 0
    private let maxReconnectionAttempts: Int = 5
    private var connectionGeneration = UUID()
    
    // Unified engine for input + output (lets AEC "see" playback)
    private var audioEngine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var playerFormat: AVAudioFormat?
    private var isRecording = false
    
    // Output metering for adaptive gating (no flags/timers)
    private var currentOutputRMS: Float = 0.0
    private let outputGateThreshold: Float = 0.008  // tweak 0.006–0.015 if needed
    private let meterQueue = DispatchQueue(label: "ai.voice.meter.queue")
    
    private var lastOutputSampleRate: Double = 24000.0
    private var webSocketURL: URL?
    private var webSocketRequest: URLRequest?
    private var realtimeConfiguration: RealtimeSessionClientConfiguration?
    private var chatEventHandlers: RealtimeChatEventHandlers?
    private var realtimeTextByContentItemId: [String: String] = [:]
    private var realtimeCanonicalSessionActive = false
    private var assistantPlaybackHoldUntil = Date.distantPast
    private var hasSentRealtimeConfigure = false
    private var playback = RealtimePlayback()

    private let capturesDeviceAudio: Bool

    override convenience init() {
        self.init(capturesDeviceAudio: true)
    }

    /// External PCM input is used for transport verification without opening a device microphone.
    init(capturesDeviceAudio: Bool) {
        self.capturesDeviceAudio = capturesDeviceAudio
        super.init()
        print("[WebSocketManager] Initialized")
        
        NotificationCenter.default.addObserver(self, selector: #selector(handleAppDidEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleAppWillEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
    }
    
    deinit {
        authorization?.dispose()
        NotificationCenter.default.removeObserver(self)
    }
    
    @objc private func handleAppDidEnterBackground() {
        print("[WebSocketManager] App entered background. Keeping audio session active.")
    }

    @objc private func handleAppWillEnterForeground() {
        print("[WebSocketManager] App will enter foreground.")
    }
    
    func connect(
        to url: URL,
        configuration: RealtimeSessionClientConfiguration,
        chatEventHandlers: RealtimeChatEventHandlers? = nil
    ) {
        guard url.scheme == "ws" || url.scheme == "wss" else {
            print("[WebSocketManager] Invalid WebSocket URL scheme.")
            DispatchQueue.main.async {
                self.connectionError = true
            }
            return
        }
        
        guard let bearerToken = KeychainHelper.bearerToken(for: url),
              !bearerToken.isEmpty else {
            print("❌ Bearer token missing")
            return
        }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")

        connect(with: request, configuration: configuration, chatEventHandlers: chatEventHandlers)
    }

    func connect(
        with request: URLRequest,
        configuration: RealtimeSessionClientConfiguration,
        chatEventHandlers: RealtimeChatEventHandlers? = nil
    ) {
        guard let url = request.url,
              url.scheme == "ws" || url.scheme == "wss" else {
            print("[WebSocketManager] Invalid WebSocket request URL scheme.")
            DispatchQueue.main.async {
                self.connectionError = true
            }
            return
        }

        let negotiated: URLRequest
        do { negotiated = try authorizationFactory?.negotiate(request) ?? request }
        catch { connectionError = true; return }
        authorization?.dispose(); authorization = nil
        authorizationIdentity = authorizationFactory == nil ? nil : OAuthCredentialState.shared.snapshot().authority
        webSocketURL = negotiated.url
        connectionGeneration = UUID()
        webSocketRequest = negotiated
        realtimeConfiguration = configuration
        self.chatEventHandlers = chatEventHandlers
        realtimeTextByContentItemId.removeAll()
        realtimeCanonicalSessionActive = false
        hasSentRealtimeConfigure = false
        playback = RealtimePlayback()
        let socket = urlSession.webSocketTask(with: negotiated)
        webSocketTask = socket
        let connectedTask = webSocketTask
        do {
            authorization = try authorizationFactory?.make(negotiated, send: { data in
                try await socket.send(.string(String(decoding: data, as: UTF8.self)))
            }, failed: { _ in socket.cancel(with: .policyViolation, reason: nil) })
        } catch { socket.cancel(with: .goingAway, reason: nil); webSocketTask = nil; connectionError = true; return }
        webSocketTask?.resume()
        DispatchQueue.main.async {
            guard self.webSocketTask === connectedTask else { return }
            self.isDisconnecting = false
            self.isConnected = true
            self.connectionError = false
            self.isReconnecting = false
            self.isSessionCreated = false
            self.isAssistantSpeaking = false
            self.assistantAudioLevel = 0.0
            self.transcript = ""
        }
        listenForMessages()
    }
    
    func disconnect() {
        authorization?.dispose(); authorization = nil
        connectionGeneration = UUID()
        isDisconnecting = true
        stopCallTimer()
        stopRecording()
        stopOutput()
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        chatEventHandlers = nil
        realtimeTextByContentItemId.removeAll()
        realtimeCanonicalSessionActive = false
        playback = RealtimePlayback()
        DispatchQueue.main.async {
            guard self.webSocketTask == nil else { return }
            self.isConnected = false
            self.isSessionCreated = false
            self.isMuted = false
            self.connectionError = false
            self.isReconnecting = false
            self.isAssistantSpeaking = false
            self.assistantAudioLevel = 0.0
            self.transcript = ""
            self.callDuration = 0
            self.reconnectionAttempts = 0
            self.audioLevel = 0.0
            self.smoothedAudioLevel = 0.0
        }
    }
    
    func listenForMessages() {
        guard let receivingTask = webSocketTask else { return }
        receivingTask.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.webSocketTask === receivingTask, !self.isDisconnecting else { return }
                self.received(result, from: receivingTask)
            }
        }
    }

    @MainActor private func received(
        _ result: Result<URLSessionWebSocketTask.Message, Error>, from receivingTask: URLSessionWebSocketTask
    ) {
        switch result {
        case .failure(let error):
            print("[WebSocketManager] WebSocket receive failed: \(error)")
            let wasDisconnecting = self.isDisconnecting
            DispatchQueue.main.async {
                guard self.webSocketTask === receivingTask, !self.isDisconnecting else { return }
                self.isConnected = false
                self.isAssistantSpeaking = false
                self.assistantAudioLevel = 0.0
                if !wasDisconnecting {
                    self.isReconnecting = true
                    self.connectionError = false
                }
            }
            self.stopCallTimer()
            self.stopOutput()
            self.stopRecording()
            if !wasDisconnecting {
                self.attemptReconnection()
            }
        case .success(.string(let message)):
            let authorization = self.authorization
            Task {
                let consumed = await authorization?.consume(Data(message.utf8)) == true
                await MainActor.run {
                    guard self.webSocketTask === receivingTask, !self.isDisconnecting else { return }
                    if !consumed { self.handleMessage(message) }
                    self.listenForMessages()
                }
            }
        case .success:
            self.listenForMessages()
        }
    }
    
    private func handleMessage(_ message: String) {
        guard let jsonData = message.data(using: .utf8) else { return }
        
        do {
            let jsonObject = try JSONSerialization.jsonObject(with: jsonData, options: [])
            guard let json = jsonObject as? [String: Any], let messageType = json["type"] as? String else { return }
            
            let response = json["response"] as? [String: Any]
            let responseId = stringValue(json["response_id"]) ?? stringValue(json["responseId"]) ?? stringValue(response?["id"])
            switch messageType {
            case "realtime.configured":
                print("[WebSocketManager] Realtime session configured.")
                transitionToActiveSessionIfNeeded(trigger: messageType)

            case "session.created":
                print("[WebSocketManager] Provider session created.")
                markRealtimeConnectionHealthy()

            case "conversation.entry.created":
                let entryData = (json["item"] as? [String: Any]) ?? json
                var metadata = realtimeMetadata(from: entryData)
                if metadata.timelineItemId == nil {
                    metadata.timelineItemId = stringValue(entryData["firstTimelineItemId"])
                }
                guard metadata.hasTimelineIdentity else {
                    break
                }
                realtimeCanonicalSessionActive = true
                markRealtimeConnectionHealthy()
                guard let role = canonicalEntryRole(from: entryData) else {
                    break
                }
                guard playback.observeEntry(metadata, assistant: role == "assistant") else { break }
                chatEventHandlers?.onRealtimeItemAdded(role, metadata)

            case "conversation.item.added":
                guard let item = json["item"] as? [String: Any] else {
                    break
                }
                var metadata = realtimeMetadata(from: item)
                if metadata.previousItemId == nil {
                    metadata.previousItemId = stringValue(json["previousItemId"])
                }
                guard metadata.hasTimelineIdentity else {
                    break
                }
                realtimeCanonicalSessionActive = true
                markRealtimeConnectionHealthy()
                guard let role = canonicalEntryRole(from: item) ?? legacyRealtimeRole(from: item) else {
                    break
                }
                guard playback.observeEntry(metadata, assistant: role == "assistant") else { break }
                chatEventHandlers?.onRealtimeItemAdded(role, metadata)

            case "conversation.entry.delta":
                guard let delta = json["delta"] as? String, !delta.isEmpty else {
                    break
                }
                let metadata = realtimeMetadata(from: json)
                guard metadata.hasTimelineIdentity, playback.accepts(metadata) else {
                    break
                }
                realtimeCanonicalSessionActive = true
                markRealtimeConnectionHealthy()
                let contentItemId = metadata.contentItemId ?? stringValue(json["messageId"]) ?? metadata.timelineItemId ?? UUID().uuidString
                let nextText = (realtimeTextByContentItemId[contentItemId] ?? "") + delta
                realtimeTextByContentItemId[contentItemId] = nextText
                guard let role = canonicalEntryRole(from: json) else {
                    break
                }
                let contentType = stringValue(json["contentType"]) ?? "text"
                self.chatEventHandlers?.onRealtimeMessageDelta(nextText, role, contentType, metadata)

            case "conversation.message.delta":
                guard let delta = json["delta"] as? String, !delta.isEmpty else {
                    break
                }
                let metadata = realtimeMetadata(from: json)
                guard metadata.hasTimelineIdentity, playback.accepts(metadata) else {
                    break
                }
                realtimeCanonicalSessionActive = true
                markRealtimeConnectionHealthy()
                let contentItemId = metadata.contentItemId ?? stringValue(json["messageId"]) ?? metadata.timelineItemId ?? UUID().uuidString
                let nextText = (realtimeTextByContentItemId[contentItemId] ?? "") + delta
                realtimeTextByContentItemId[contentItemId] = nextText
                guard let role = legacyRealtimeRole(from: json) else {
                    break
                }
                let contentType = stringValue(json["contentType"]) ?? "text"
                self.chatEventHandlers?.onRealtimeMessageDelta(nextText, role, contentType, metadata)

            case "conversation.entry.content_item.updated":
                let metadata = realtimeMetadata(from: json)
                guard metadata.hasTimelineIdentity else {
                    break
                }
                realtimeCanonicalSessionActive = true
                markRealtimeConnectionHealthy()
                guard let role = canonicalEntryRole(from: json, allowToolRole: true) else {
                    break
                }
                let text = stringValue(json["text"])
                let contentItem = decodedContentItem(from: json["contentItem"])
                    ?? text.map { MessageContentItem(type: "text", text: $0, url: nil, contentItemId: metadata.contentItemId) }
                // Suppress interrupted speech fragments only. Tool updates and saved records
                // still belong in the conversation, even when the user interrupts the audio.
                if role == "assistant", contentItem?.type == "text", !playback.accepts(metadata) { break }
                if let contentItemId = metadata.contentItemId, let text {
                    realtimeTextByContentItemId[contentItemId] = text
                }
                self.chatEventHandlers?.onRealtimeContentItemUpdated(role, text, contentItem, metadata)

            case "conversation.message.content_item.updated":
                let metadata = realtimeMetadata(from: json)
                guard metadata.hasTimelineIdentity else {
                    break
                }
                realtimeCanonicalSessionActive = true
                markRealtimeConnectionHealthy()
                guard let role = legacyRealtimeRole(from: json, allowToolRole: true) else {
                    break
                }
                let text = stringValue(json["text"])
                let contentItem = decodedContentItem(from: json["contentItem"])
                    ?? text.map { MessageContentItem(type: "text", text: $0, url: nil, contentItemId: metadata.contentItemId) }
                // Suppress interrupted speech fragments only. Tool updates and saved records
                // still belong in the conversation, even when the user interrupts the audio.
                if role == "assistant", contentItem?.type == "text", !playback.accepts(metadata) { break }
                if let contentItemId = metadata.contentItemId, let text {
                    realtimeTextByContentItemId[contentItemId] = text
                }
                self.chatEventHandlers?.onRealtimeContentItemUpdated(role, text, contentItem, metadata)

            case "conversation.entry.completed":
                let metadata = realtimeMetadata(from: json)
                guard metadata.hasTimelineIdentity else {
                    break
                }
                let messageObject = json["message"] as? [String: Any]
                let messageId = stringValue(messageObject?["id"])
                let sequence = intValue(messageObject?["sequence"])
                let contentItems = decodedContentItems(fromMessageObject: json["message"], fallbackContent: json["content"])
                realtimeCanonicalSessionActive = true
                markRealtimeConnectionHealthy()
                guard let role = completedEntryRole(from: json, messageObject: messageObject) else {
                    break
                }
                self.chatEventHandlers?.onRealtimeMessageCompleted(role, messageId, sequence, contentItems, metadata)
                if role == "assistant" {
                    self.chatEventHandlers?.onSavedConversationSources(messageId, self.decodedConversationSources(from: json["message"]))
                    self.chatEventHandlers?.onSavedMessageSources(messageId, self.decodedWebSources(from: json["message"]))
                }

            case "conversation.message.persisted":
                guard let messageObject = json["message"] as? [String: Any] else {
                    break
                }
                let metadata = realtimeMetadata(from: json)
                guard metadata.hasTimelineIdentity else {
                    break
                }
                let messageId = stringValue(messageObject["id"])
                let sequence = intValue(messageObject["sequence"])
                let contentItems = decodedContentItems(fromMessageObject: messageObject)
                realtimeCanonicalSessionActive = true
                markRealtimeConnectionHealthy()
                guard let role = persistedMessageRole(from: messageObject) else {
                    break
                }
                self.chatEventHandlers?.onRealtimeMessageCompleted(role, messageId, sequence, contentItems, metadata)
                if role == "assistant" {
                    self.chatEventHandlers?.onSavedConversationSources(messageId, self.decodedConversationSources(from: json["message"]))
                    self.chatEventHandlers?.onSavedMessageSources(messageId, self.decodedWebSources(from: json["message"]))
                }

            case "conversation.message.completed":
                let metadata = realtimeMetadata(from: json)
                guard metadata.hasTimelineIdentity else {
                    break
                }
                let messageObject = json["message"] as? [String: Any]
                let messageId = stringValue(messageObject?["id"])
                let sequence = intValue(messageObject?["sequence"])
                let contentItems = decodedContentItems(fromMessageObject: json["message"])
                realtimeCanonicalSessionActive = true
                markRealtimeConnectionHealthy()
                guard let role = legacyRealtimeRole(from: json, messageObject: messageObject) else {
                    break
                }
                self.chatEventHandlers?.onRealtimeMessageCompleted(role, messageId, sequence, contentItems, metadata)
                if role == "assistant" {
                    self.chatEventHandlers?.onSavedConversationSources(messageId, self.decodedConversationSources(from: json["message"]))
                    self.chatEventHandlers?.onSavedMessageSources(messageId, self.decodedWebSources(from: json["message"]))
                }

            case "conversation.entry.interrupted", "conversation.item.interrupted":
                let metadata = realtimeMetadata(from: json)
                guard metadata.hasTimelineIdentity, let active = playback.interruptEntry(metadata) else { break }
                realtimeCanonicalSessionActive = true
                markRealtimeConnectionHealthy()
                if active { clearOutput() }
                chatEventHandlers?.onRealtimeItemInterrupted(metadata)

            case "realtime.tool_approval_decision.accepted":
                markRealtimeConnectionHealthy()

            case "realtime.response.continuation.waiting_for_playback":
                guard let continuationId = stringValue(json["continuationId"])?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                      !continuationId.isEmpty else {
                    break
                }

                markRealtimeConnectionHealthy()
                handlePlaybackContinuationWaiting(continuationId, responseId: responseId,
                                                  supportsCancellation: json["playbackCancellation"] as? Bool == true)
                
            case "response.output_audio_transcript.delta":
                if realtimeCanonicalSessionActive || !playback.accepts(responseId: responseId) {
                    break
                }
                if let delta = json["delta"] as? String {
                    markRealtimeConnectionHealthy()
                    self.transcript += delta
                }

            case "conversation.item.input_audio_transcription.completed":
                let metadata = realtimeMetadata(from: json)
                if metadata.hasTimelineIdentity {
                    let transcript = stringValue(json["transcript"])?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if transcript.isEmpty {
                        markRealtimeConnectionHealthy()
                        self.chatEventHandlers?.onRealtimeItemRemoved(metadata)
                    }
                    break
                }

                if realtimeCanonicalSessionActive {
                    break
                }

                if let transcript = json["transcript"] as? String,
                   !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let itemId = json["item_id"] as? String
                    markRealtimeConnectionHealthy()
                    self.chatEventHandlers?.onUserTranscriptCompleted(transcript.trimmingCharacters(in: .whitespacesAndNewlines), itemId)
                }

            case "message.text.delta":
                if realtimeCanonicalSessionActive {
                    break
                }

                if let delta = json["delta"] as? String, !delta.isEmpty {
                    let contentItemId = json["contentItemId"] as? String
                    markRealtimeConnectionHealthy()
                    self.chatEventHandlers?.onMessageTextDelta(delta, contentItemId)
                }

            case "message.intermediate.delta":
                if realtimeCanonicalSessionActive {
                    break
                }

                if let delta = json["delta"] as? String, !delta.isEmpty {
                    let contentItemId = json["contentItemId"] as? String
                    markRealtimeConnectionHealthy()
                    self.chatEventHandlers?.onIntermediateTextDelta(delta, contentItemId)
                }

            case "message.intermediate.completed":
                if realtimeCanonicalSessionActive {
                    break
                }

                let contentItems = decodedContentItems(fromMessageObject: json["message"])
                if !contentItems.isEmpty {
                    markRealtimeConnectionHealthy()
                    self.chatEventHandlers?.onIntermediateCompleted(contentItems)
                }

            case "message.tool_invocation.updated":
                if realtimeCanonicalSessionActive {
                    break
                }

                if let contentItem = decodedContentItem(from: json["toolInvocation"]) {
                    markRealtimeConnectionHealthy()
                    self.chatEventHandlers?.onToolInvocationUpdated(contentItem)
                }

            case "message.completed":
                if realtimeCanonicalSessionActive {
                    break
                }

                let messageObject = json["message"] as? [String: Any]
                let messageId = messageObject?["id"] as? String
                let contentItems = decodedContentItems(fromMessageObject: json["message"])
                markRealtimeConnectionHealthy()
                self.chatEventHandlers?.onMessageCompleted(messageId, contentItems)
                self.chatEventHandlers?.onSavedConversationSources(messageId, self.decodedConversationSources(from: json["message"]))
                self.chatEventHandlers?.onSavedMessageSources(messageId, self.decodedWebSources(from: json["message"]))
                
            case "response.output_audio.delta":
                guard playback.accepts(responseId: responseId), let base64 = json["delta"] as? String else { break }
                markRealtimeConnectionHealthy()
                playAIBase64(base64, responseId: responseId)

            case "input_audio_buffer.speech_started":
                print("[WebSocketManager] Speech started, clearing audio.")
                markRealtimeConnectionHealthy()
                self.isAssistantSpeaking = false
                self.assistantAudioLevel = 0.0
                self.chatEventHandlers?.onSpeechStarted()
                clearOutput()
                
            case "response.created":
                playback.observeResponse(responseId)
                markRealtimeConnectionHealthy()

            case "response.done":
                let status = stringValue(response?["status"])
                if status == "completed" {
                    playback.observeResponse(responseId)
                } else if let status, ["cancelled", "failed", "incomplete"].contains(status),
                          playback.shouldClearFailedResponse(responseId) {
                    clearOutput()
                }
                markRealtimeConnectionHealthy()

            case "error":
                let errorText: String
                if let data = json["data"] as? String {
                    errorText = data
                } else if let message = json["message"] as? String {
                    errorText = message
                } else {
                    errorText = "Realtime session error."
                }
                print("[WebSocketManager] Realtime error: \(errorText)")
                guard !isSessionCreated else {
                    print("[WebSocketManager] Keeping active realtime session alive after non-fatal provider error.")
                    markRealtimeConnectionHealthy()
                    return
                }

                self.connectionError = true
                
            default:
                print("[WebSocketManager] Unhandled message type: \(messageType)")
            }
        } catch {
            print("[WebSocketManager] Failed to parse message: \(error)")
        }
    }

    private func markRealtimeConnectionHealthy() {
        DispatchQueue.main.async {
            self.isConnected = true
            self.isReconnecting = false
            self.connectionError = false
            self.reconnectionAttempts = 0
        }
    }

    func sendRealtimeToolApprovalDecision(
        approvalRequestId: String,
        decision: RunApprovalDecisionInFlight,
        completion: @escaping (Error?) -> Void
    ) {
        guard let webSocketTask, isConnected else {
            DispatchQueue.main.async {
                completion(NSError(
                    domain: "WebSocketManager",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "No active realtime voice session is available for tool approval decisions."]
                ))
            }
            return
        }

        let payload: [String: Any] = [
            "type": "realtime.tool_approval_decision",
            "approvalRequestId": approvalRequestId,
            "decision": decision == .approving ? "approve" : "reject",
        ]

        do {
            let data = try JSONSerialization.data(withJSONObject: payload, options: [])
            guard let message = String(data: data, encoding: .utf8) else {
                throw NSError(
                    domain: "WebSocketManager",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Failed to encode realtime approval decision."]
                )
            }

            webSocketTask.send(.string(message)) { error in
                DispatchQueue.main.async {
                    completion(error)
                }
            }
        } catch {
            DispatchQueue.main.async {
                completion(error)
            }
        }
    }

    private func handlePlaybackContinuationWaiting(_ id: String, responseId: String?, supportsCancellation: Bool) {
        sendReceipts(playback.wait(id, responseId: responseId, supportsCancellation: supportsCancellation))
        guard playback.waiting(id) else { return }
        let expected = connectionGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, self.connectionGeneration == expected else { return }
            self.sendReceipts(self.playback.timeout(id))
        }
    }

    /// Only the socket which received this wait can acknowledge it. An uncertain send
    /// is terminal. Never issue a response request, replay input or resubmit approval.
    private func sendReceipts(_ receipts: [RealtimePlayback.Receipt]) {
        guard let webSocketTask, !isDisconnecting else { return }
        for receipt in receipts {
            let event = receipt.completed ? "playback_completed" : "playback_cancelled"
            let payload = ["type": "realtime.response.continuation." + event, "continuationId": receipt.id]
            guard let data = try? JSONEncoder().encode(payload) else { continue }
            webSocketTask.send(.string(String(decoding: data, as: UTF8.self))) { _ in /* Best effort; do not retry stale realtime data. */ }
        }
    }

    private func transitionToActiveSessionIfNeeded(trigger: String) {
        guard let currentTask = webSocketTask, !isDisconnecting else { return }
        let wasAlreadyActive = isSessionCreated

        DispatchQueue.main.async {
            guard self.webSocketTask === currentTask, !self.isDisconnecting else { return }
            self.isSessionCreated = true
            self.isDisconnecting = false
            self.isReconnecting = false
            self.connectionError = false
            self.reconnectionAttempts = 0
        }

        guard !wasAlreadyActive else {
            print("[WebSocketManager] Ignoring duplicate session-ready signal from \(trigger).")
            return
        }

        print("[WebSocketManager] Realtime call became active from \(trigger).")
        startCallTimer()
        if capturesDeviceAudio { startRecording() }
    }

    private func sendRealtimeConfigureIfNeeded() {
        guard let webSocketTask, let configuration = realtimeConfiguration, !hasSentRealtimeConfigure else {
            return
        }

        hasSentRealtimeConfigure = true

        let trimmedInstructions = configuration.instructions?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedInstructions = (trimmedInstructions?.isEmpty == false) ? trimmedInstructions : nil
        let tools = configuration.toolNames?.map { RealtimeConfigureEnvelope.Payload.Tool(name: $0) }
        let voice = configuration.voice?.trimmingCharacters(in: .whitespacesAndNewlines)

        let envelope = RealtimeConfigureEnvelope(
            payload: .init(
                useAudio: true,
                instructions: normalizedInstructions,
                tools: tools,
                voice: (voice?.isEmpty == false) ? voice : nil,
                model: configuration.model
            )
        )

        do {
            let data = try JSONEncoder().encode(envelope)
            guard let message = String(data: data, encoding: .utf8) else {
                print("[WebSocketManager] Failed to encode realtime.configure as UTF-8 string.")
                return
            }

            webSocketTask.send(.string(message)) { [weak self] error in
                if let error {
                    print("[WebSocketManager] Failed to send realtime.configure: \(error)")
                    DispatchQueue.main.async {
                        self?.hasSentRealtimeConfigure = false
                        self?.connectionError = true
                        self?.isConnected = false
                    }
                    return
                }

                print("[WebSocketManager] Sent realtime.configure")
            }
        } catch {
            print("[WebSocketManager] Failed to encode realtime.configure payload: \(error)")
            DispatchQueue.main.async {
                self.connectionError = true
                self.isConnected = false
            }
        }
    }

    func urlSession(_: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol _: String?) {
        DispatchQueue.main.async {
            guard self.webSocketTask === webSocketTask, !self.isDisconnecting else { return }
            self.sendRealtimeConfigureIfNeeded()
        }
    }

    func urlSession(_: URLSession, webSocketTask _: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let reasonText = reason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        print("[WebSocketManager] WebSocket closed with code \(closeCode.rawValue). \(reasonText)")
    }
    
    
    private func startRecording() {
        guard !isRecording, !isDisconnecting, webSocketTask != nil else { return }
        print("[WebSocketManager] Recording started...")
        isRecording = true

        let desiredSampleRate: Double = 24000.0
        lastOutputSampleRate = desiredSampleRate
        let audioSession = AVAudioSession.sharedInstance()
        do {
            try audioSession.setCategory(.playAndRecord,
                                         mode: .voiceChat,
                                         options: [.defaultToSpeaker, .allowBluetoothHFP])
            try audioSession.setPreferredSampleRate(desiredSampleRate)
            try audioSession.setPreferredInputNumberOfChannels(1)
            try audioSession.setPreferredOutputNumberOfChannels(1)
            try audioSession.setPreferredIOBufferDuration(0.01)
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
            print("[WebSocketManager] Audio session configured successfully.")
        } catch {
            isRecording = false
            print("[WebSocketManager] Failed to set up audio session: \(error)")
            return
        }
        
        // Attach/connect player with explicit mono Float32 @ desiredSampleRate
        if !audioEngine.attachedNodes.contains(player) {
            audioEngine.attach(player)
        }
        let explicitPlayerFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                                 sampleRate: desiredSampleRate,
                                                 channels: 1,
                                                 interleaved: false)!
        audioEngine.disconnectNodeOutput(player)
        audioEngine.connect(player, to: audioEngine.mainMixerNode, format: explicitPlayerFormat)
        self.playerFormat = explicitPlayerFormat
        audioEngine.mainMixerNode.outputVolume = 0.9
        
        // Install an OUTPUT tap for metering (adaptive gate)
        audioEngine.mainMixerNode.removeTap(onBus: 0)
        audioEngine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: explicitPlayerFormat) { [weak self] buf, _ in
            guard let self = self, let ch = buf.floatChannelData?.pointee else { return }
            let n = Int(buf.frameLength)
            if n == 0 { return }
            var sum: Float = 0
            for i in 0..<n { sum += ch[i] * ch[i] }
            let rms = sqrtf(sum / Float(n))
            self.updateOutputMeter(rms)
        }

        // MIC input tap (unchanged except we enforce mono Float32 path)
        let inputNode = audioEngine.inputNode
        let bus = 0
        let inputFormat = inputNode.inputFormat(forBus: bus)
        
        guard let desiredFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                                sampleRate: desiredSampleRate,
                                                channels: 1,
                                                interleaved: false) else {
            print("[WebSocketManager] Failed to create desired audio format")
            return
        }

        inputNode.removeTap(onBus: bus)
        inputNode.installTap(onBus: bus, bufferSize: 1024, format: inputFormat) { [weak self] (buffer, _) in
            guard let self = self else { return }

            guard let convertedBuffer = AVAudioPCMBuffer(
                pcmFormat: desiredFormat,
                frameCapacity: AVAudioFrameCount(ceil(desiredSampleRate * Double(buffer.frameLength) / inputFormat.sampleRate))
            ) else {
                print("[WebSocketManager] Failed to create converted buffer")
                return
            }

            guard let converter = AVAudioConverter(from: inputFormat, to: desiredFormat) else {
                print("[WebSocketManager] Failed to create AVAudioConverter")
                return
            }

            var convError: NSError?
            let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
                outStatus.pointee = .haveData
                return buffer
            }

            converter.convert(to: convertedBuffer, error: &convError, withInputFrom: inputBlock)

            if let convError = convError {
                print("[WebSocketManager] Error converting audio buffer: \(convError)")
                return
            }

            let pcm16Data = self.convertToPCM16(buffer: convertedBuffer)
            if pcm16Data.isEmpty {
                print("[WebSocketManager] Audio buffer is empty")
                return
            }

            self.sendAudio(pcm16Array: pcm16Data)
        }

        do {
            audioEngine.prepare()
            try audioEngine.start()
            if !player.isPlaying { player.play() }
            print("[WebSocketManager] Audio engine started")
        } catch {
            print("[WebSocketManager] Failed to start audio engine: \(error)")
        }
    }

    private func stopRecording() {
        // Accessing inputNode can create an audio unit, even on a socket that never
        // opened the microphone. Only tear down the graph after a real start.
        guard isRecording else { return }
        print("[WebSocketManager] Stopping recording...")
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.mainMixerNode.removeTap(onBus: 0)
        audioEngine.stop()
        if player.isPlaying { player.stop() }
        isRecording = false
        meterQueue.async { self.currentOutputRMS = 0 }
        assistantPlaybackHoldUntil = Date.distantPast
        playback = RealtimePlayback()
        DispatchQueue.main.async {
            self.isAssistantSpeaking = false
            self.assistantAudioLevel = 0.0
        }
    }
    
    private func updateOutputMeter(_ rms: Float) {
        self.meterQueue.async {
            self.currentOutputRMS = rms
            let normalizedOutputLevel = CGFloat(min(max(rms / 0.12, 0), 1))
            DispatchQueue.main.async {
                let heldPlayback = Date() < self.assistantPlaybackHoldUntil
                let decayedLevel = max(normalizedOutputLevel, self.assistantAudioLevel * 0.82)
                let shouldShowAssistant = heldPlayback || decayedLevel > 0.035

                self.isAssistantSpeaking = shouldShowAssistant
                self.assistantAudioLevel = shouldShowAssistant
                    ? max(decayedLevel, heldPlayback ? 0.14 : 0)
                    : 0.0
            }
        }
    }

    private func convertToPCM16(buffer: AVAudioPCMBuffer) -> [Int16] {
        var pcm16Array: [Int16] = []
        
        guard let floatChannelData = buffer.floatChannelData else {
            print("[WebSocketManager] No float channel data")
            return pcm16Array
        }

        let channelData = floatChannelData[0]
        let frameLength = Int(buffer.frameLength)
        
        pcm16Array.reserveCapacity(frameLength)
        for i in 0..<frameLength {
            let sample = channelData[i]
            let clampedSample = max(-1.0, min(sample, 1.0))
            let pcm16Sample = Int16(clampedSample * Float(Int16.max))
            pcm16Array.append(pcm16Sample)
        }
        
        return pcm16Array
    }
    
    func sendAudio(pcm16Array: [Int16], channelId _: UInt8 = 1) {
        guard !pcm16Array.isEmpty else {
            DispatchQueue.main.async {
                self.smoothedAudioLevel = 0.0
                self.audioLevel = 0.0
            }
            return
        }
        
        // Adaptive gate: if our own output is loud right now, don't feed it back.
        var outRMS: Float = 0
        meterQueue.sync { outRMS = self.currentOutputRMS }
        if outRMS > outputGateThreshold {
            let silence = Array(repeating: Int16(0), count: pcm16Array.count)
            sendPCM16Data(silence)
            // Keep UI meters responsive even if we gated upstream:
            DispatchQueue.main.async {
                self.smoothedAudioLevel = max(0, self.smoothedAudioLevel * (1 - self.smoothingFactor))
                self.audioLevel = self.smoothedAudioLevel
            }
            return
        }
        
        // Calculate RMS for mic level UI (unchanged)
        let rms = sqrt(pcm16Array.map { Float($0) * Float($0) }.reduce(0, +) / Float(pcm16Array.count))
        let rawLevel = CGFloat(min(rms / Float(Int16.max), 1.0))
        let amplificationFactor: CGFloat = 10.0
        let amplifiedLevel = rawLevel * amplificationFactor
        let clampedLevel = min(amplifiedLevel, 1.0)
        
        DispatchQueue.main.async {
            self.smoothedAudioLevel = (self.smoothedAudioLevel * (1 - self.smoothingFactor)) + (clampedLevel * self.smoothingFactor)
            self.audioLevel = self.smoothedAudioLevel
        }
        
        if isMuted {
            let silence = Array(repeating: Int16(0), count: pcm16Array.count)
            sendPCM16Data(silence)
            print("[WebSocketManager] Mute is ON. Sent silence audio chunk.")
        } else {
            sendPCM16Data(pcm16Array)
        }
    }

    private func sendPCM16Data(_ pcm16Array: [Int16]) {
        print("[WebSocketManager] Preparing to send audio chunk...")
        
        guard isConnected else {
            print("[WebSocketManager] Not connected. Cannot send audio.")
            return
        }
        
        var data = Data()

        let littleEndianSamples = pcm16Array.map { $0.littleEndian }

        littleEndianSamples.withUnsafeBytes { bytes in
            data.append(contentsOf: bytes)
        }

        webSocketTask?.send(.data(data)) { error in
            if let error = error {
                print("[WebSocketManager] Failed to send audio: \(error)")
            } else {
                print("[WebSocketManager] Sent audio chunk (\(data.count) bytes)")
            }
        }
    }
    
    private func startCallTimer() {
        guard callTimer == nil else { return }
        print("[WebSocketManager] Starting call timer...")
        DispatchQueue.main.async {
            self.callDuration = 0
        }
        
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            self.callDuration += 1
            print("[WebSocketManager] Call duration updated: \(self.callDuration) seconds")
        }
        timer.resume()
        callTimer = timer
    }
    
    private func stopCallTimer() {
        print("[WebSocketManager] Stopping call timer...")
        callTimer?.cancel()
        callTimer = nil
        DispatchQueue.main.async {
            self.callDuration = 0
        }
    }
    
    private func attemptReconnection() {
        guard reconnectionAttempts < maxReconnectionAttempts else {
            print("[WebSocketManager] Maximum reconnection attempts reached.")
            DispatchQueue.main.async {
                self.isReconnecting = false
                self.connectionError = true
            }
            return
        }
        
        let delay = pow(2.0, Double(reconnectionAttempts))
        let expectedGeneration = connectionGeneration
        print("[WebSocketManager] Attempting to reconnect in \(delay) seconds...")
        reconnectionAttempts += 1
        
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.connectionGeneration == expectedGeneration else { return }
            if self.isDisconnecting {
                print("[WebSocketManager] Manual disconnect in progress. Not attempting reconnection.")
                return
            }
            if let url = self.webSocketURL {
                if var request = self.webSocketRequest {
                    if let authority = self.authorizationIdentity {
                        let current = OAuthCredentialState.shared.snapshot()
                        guard current.authority == authority, let token = current.accessToken else { self.disconnect(); return }
                        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                    }
                    self.connect(
                        with: request,
                        configuration: self.realtimeConfiguration ?? .init(instructions: nil, toolNames: nil, voice: nil),
                        chatEventHandlers: self.chatEventHandlers
                    )
                } else {
                    self.connect(
                        to: url,
                        configuration: self.realtimeConfiguration ?? .init(instructions: nil, toolNames: nil, voice: nil)
                    )
                }
            } else {
                print("[WebSocketManager] WebSocket URL not set. Cannot reconnect.")
            }
        }
    }

    private func realtimeMetadata(from json: [String: Any]) -> RealtimeTimelineMetadata {
        let messageObject = json["message"] as? [String: Any]
        let realtimeObject = messageObject?["realtime"] as? [String: Any]
        let persistedSource = realtimeObject?["source"] as? [String: Any]

        return RealtimeTimelineMetadata(
            sessionId: stringValue(json["sessionId"]) ?? stringValue(persistedSource?["sessionId"]) ?? stringValue(json["realtimeSessionId"]),
            turnId: stringValue(json["turnId"]) ?? stringValue(persistedSource?["turnId"]) ?? stringValue(json["interactionId"]),
            entryId: stringValue(json["entryId"]) ?? stringValue(persistedSource?["entryId"]),
            entryIndex: intValue(json["entryIndex"]),
            previousEntryId: json.keys.contains("previousEntryId") ? stringValue(json["previousEntryId"]) : nil,
            timelineItemId: stringValue(json["timelineItemId"]) ?? stringValue(persistedSource?["timelineItemId"]) ?? stringValue(json["itemId"]) ?? stringValue(json["id"]) ?? stringValue(json["firstTimelineItemId"]) ?? stringValue(json["lastTimelineItemId"]),
            previousItemId: json.keys.contains("previousItemId") ? stringValue(json["previousItemId"]) : nil,
            contentItemId: stringValue(json["contentItemId"]) ?? stringValue(persistedSource?["contentItemId"]) ?? stringValue(json["messageId"]),
            interactionId: stringValue(json["interactionId"]),
            interactionUserItemId: stringValue(json["interactionUserItemId"]),
            receivedSequence: intValue(json["receivedSequence"]),
            displayMessageId: stringValue(json["displayMessageId"]),
            displayMessageRole: stringValue(json["entryRole"]) ?? stringValue(json["displayMessageRole"])
        )
    }

    private func canonicalEntryRole(
        from json: [String: Any],
        messageObject: [String: Any]? = nil,
        allowToolRole: Bool = false
    ) -> String? {
        normalizedRealtimeRole(stringValue(json["entryRole"]))
            ?? normalizedRealtimeRole(stringValue(json["role"]), allowToolRole: allowToolRole)
            ?? normalizedRealtimeRole(stringValue(messageObject?["role"]))
    }

    private func legacyRealtimeRole(
        from json: [String: Any],
        messageObject: [String: Any]? = nil,
        allowToolRole: Bool = false
    ) -> String? {
        normalizedRealtimeRole(stringValue(json["displayMessageRole"]))
            ?? normalizedRealtimeRole(stringValue(json["role"]), allowToolRole: allowToolRole)
            ?? normalizedRealtimeRole(stringValue(messageObject?["role"]))
    }

    private func completedEntryRole(from json: [String: Any], messageObject: [String: Any]?) -> String? {
        if normalizedRealtimeRole(stringValue(json["entryRole"])) == "user"
            || normalizedRealtimeRole(stringValue(messageObject?["role"])) == "user" {
            return "user"
        }

        if normalizedRealtimeRole(stringValue(json["entryRole"])) == "assistant"
            || normalizedRealtimeRole(stringValue(messageObject?["role"])) == "assistant" {
            return "assistant"
        }

        return nil
    }

    private func persistedMessageRole(from messageObject: [String: Any]) -> String? {
        normalizedRealtimeRole(stringValue(messageObject["role"]))
    }

    private func normalizedRealtimeRole(_ role: String?, allowToolRole: Bool = false) -> String? {
        guard let role else {
            return nil
        }

        if role == "user" || role == "assistant" {
            return role
        }

        if allowToolRole, role == "tool" {
            return role
        }

        return nil
    }

    private func stringValue(_ value: Any?) -> String? {
        guard let value else {
            return nil
        }

        if value is NSNull {
            return nil
        }

        if let string = value as? String, !string.isEmpty {
            return string
        }

        return nil
    }

    private func intValue(_ value: Any?) -> Int? {
        if let int = value as? Int {
            return int
        }

        if let double = value as? Double {
            return Int(double)
        }

        if let string = value as? String {
            return Int(string)
        }

        return nil
    }

    private func decodedContentItems(fromMessageObject messageObject: Any?, fallbackContent: Any? = nil) -> [MessageContentItem] {
        let rawContent: [[String: Any]]?
        if let messageDictionary = messageObject as? [String: Any],
           let messageContent = messageDictionary["content"] as? [[String: Any]] {
            rawContent = messageContent
        } else {
            rawContent = fallbackContent as? [[String: Any]]
        }

        guard let rawContent else {
            return []
        }

        return rawContent.compactMap(decodedContentItem(from:))
    }

    private func decodedConversationSources(from rawMessage: Any?) -> [ConversationSource]? {
        guard let message = rawMessage as? [String: Any], let references = message["conversationSources"] as? [[String: Any]],
              let data = try? JSONSerialization.data(withJSONObject: references) else { return nil }
        return try? JSONDecoder().decode([ConversationSource].self, from: data)
    }

    private func decodedWebSources(from rawMessage: Any?) -> MessageWebSources? {
        guard let message = rawMessage as? [String: Any], let value = message["webSources"],
              JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }

        return try? JSONDecoder().decode(MessageWebSources.self, from: data)
    }

    private func decodedContentItem(from rawValue: Any?) -> MessageContentItem? {
        guard let dictionary = rawValue as? [String: Any],
              JSONSerialization.isValidJSONObject(dictionary),
              let data = try? JSONSerialization.data(withJSONObject: dictionary) else {
            return nil
        }

        return try? JSONDecoder().decode(MessageContentItem.self, from: data)
    }
}

// MARK: - Output helpers (engine-backed playback)
private extension WebSocketManager {
    /// Plays base64-encoded 16-bit little-endian PCM mono at `sampleRate`
    func playAIBase64(_ base64: String, responseId: String?) {
        guard let data = Data(base64Encoded: base64), !data.isEmpty, data.count.isMultiple(of: 2),
              let format = playerFormat, audioEngine.isRunning,
              let buffer = makeFloat32Buffer(fromPCM16LE: data, format: format) else {
            sendReceipts(playback.interrupt(responseId: responseId))
            return
        }
        guard let ticket = playback.schedule(responseId: responseId) else { return }
        assistantPlaybackHoldUntil = Date().addingTimeInterval(0.35)
        assistantAudioLevel = max(assistantAudioLevel, 0.18)
        if !player.isPlaying { player.play() }
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.sendReceipts(self.playback.finish(ticket))
            }
        }
    }

    func clearOutput() {
        // stop() may synchronously release pending audio callbacks. Invalidate tickets first.
        sendReceipts(playback.interrupt())
        if player.isPlaying { player.stop() }
        assistantPlaybackHoldUntil = Date.distantPast
        isAssistantSpeaking = false
        assistantAudioLevel = 0.0
        if audioEngine.isRunning, !player.isPlaying { player.play() }
    }

    func stopOutput() {
        if player.isPlaying { player.stop() }
        assistantPlaybackHoldUntil = Date.distantPast
        playback = RealtimePlayback()
        DispatchQueue.main.async {
            self.isAssistantSpeaking = false
            self.assistantAudioLevel = 0.0
        }
    }
    
    /// Convert raw Int16 mono PCM (little-endian) to Float32 mono buffer matching `format`.
    func makeFloat32Buffer(fromPCM16LE data: Data, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard format.commonFormat == .pcmFormatFloat32, format.channelCount == 1 else {
            print("[WebSocketManager] Unexpected player format (need Float32 mono).")
            return nil
        }
        let bytesPerSample = MemoryLayout<Int16>.size
        let sampleCount = data.count / bytesPerSample
        guard sampleCount > 0 else { return nil }
        
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: AVAudioFrameCount(sampleCount)) else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(sampleCount)
        
        data.withUnsafeBytes { rawPtr in
            guard let src = rawPtr.bindMemory(to: Int16.self).baseAddress else { return }
            let dst = buffer.floatChannelData![0]
            let scale: Float = 1.0 / Float(Int16.max)
            for i in 0..<sampleCount {
                dst[i] = Float(src[i]) * scale
            }
        }
        return buffer
    }
}
