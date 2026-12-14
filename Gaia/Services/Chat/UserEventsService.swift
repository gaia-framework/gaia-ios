import GaiaSDK
import Foundation

struct UserEventStreamHandlers {
    var onEvent: (@MainActor (UserEvent, UserEventDeliveryMetadata) async -> Void)?
    var onReplayCompleted: (@MainActor (UserEventsReplayStatus) async -> Void)?
    var onConnectionStateChanged: (@MainActor (Bool) async -> Void)?
}

struct StreamUserEventsResult {
    let lastSequence: Int?
    let cursors: UserEventCursors?
}

struct UserEventDeliveryMetadata {
    let replayed: Bool
}

struct UserEventsReplayStatus {
    let cursors: UserEventCursors?
    let replayedCount: Int?
    let lastSequence: Int?
    let completed: Bool
}

enum SessionPresenceAppState: String, Sendable {
    case foreground
    case background
    case inactive
}

actor UserEventsService {
    private let apiClient: APIClient
    private let session: URLSession
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    // The server trusts foreground conversation presence for ten seconds.
    private let heartbeatIntervalNanoseconds: UInt64 = 8_000_000_000
    private let updateThrottleNanoseconds: UInt64 = 5_000_000_000

    private var webSocketTask: URLSessionWebSocketTask?
    private var authorization: WebSocketAuthorization?
    private var heartbeatTask: Task<Void, Never>?
    private var activeConversationId: String?
    private var appState: SessionPresenceAppState = .foreground
    private var lastInteractionAt = Date()
    private var lastPresenceUpdateAt: UInt64 = 0
    private var presenceSequence = 0
    private let deviceId: String
    private let sessionId: String
    private let logPrefix = "[UserEventsService]"

    init(apiClient: APIClient) {
        self.apiClient = apiClient
        self.session = ServerProfile.isSelectable ? GaiaNetworkSession.isolated : URLSession(configuration: .default)
        self.encoder = JSONEncoder()
        self.decoder = JSONDecoder()
        self.deviceId = Self.loadOrCreateDeviceId()
        self.sessionId = UUID().uuidString.lowercased()
    }

    func streamMeEvents(
        cursors: UserEventCursors? = nil,
        after: Int? = nil,
        handlers: UserEventStreamHandlers = .init()
    ) async throws -> StreamUserEventsResult {
        await disconnect()

        print("\(logPrefix) opening session websocket deviceId=\(deviceId) sessionId=\(sessionId)")

        let original = try apiClient.makeWebSocketRequest(
            route: "session",
            queryItems: [URLQueryItem(name: "platform", value: "ios")]
        )

        let factory = WebSocketAuthorizationFactory(api: apiClient)
        let request = try factory.negotiate(original)
        let socket = session.webSocketTask(with: request)
        let authorization = try factory.make(request, send: { data in
            try await socket.send(.string(String(decoding: data, as: UTF8.self)))
        }, failed: { _ in socket.cancel(with: .policyViolation, reason: nil) })
        self.authorization = authorization
        defer { authorization.dispose() }
        webSocketTask = socket
        socket.resume()

        var didReportConnected = false
        var lastSequence = after
        var lastCursors = cursors

        do {
            try await withTaskCancellationHandler(operation: {
                while !Task.isCancelled {
                    let message = try await receiveMessage(from: socket)

                    guard case .string(let text) = message,
                          let data = text.data(using: .utf8) else {
                        continue
                    }

                    if await authorization.consume(data) { continue }
                    guard webSocketTask === socket else { throw CancellationError() }
                    let envelope = try decoder.decode(SessionEnvelope.self, from: data)

                    switch envelope.type {
                    case "session.connected":
                        if !didReportConnected {
                            print("\(logPrefix) session.connected deviceId=\(deviceId) sessionId=\(sessionId)")
                            didReportConnected = true
                            await handlers.onConnectionStateChanged?(true)
                            try await sendJSON(
                                UserEventsSubscribeEnvelope(
                                    type: "user_events.subscribe",
                                    payload: UserEventsSubscribePayload(afterSequence: after, cursors: cursors)
                                ),
                                over: socket
                            )
                            try await sendPresenceMessage(type: "presence.hello", force: true, over: socket)
                            startHeartbeatLoop(using: socket)
                        }

                    case "user_events.event":
                        guard let payload = envelope.payload,
                              let payloadData = try? encoder.encode(payload) else {
                            continue
                        }

                        let eventEnvelope = try decoder.decode(UserEventsEventEnvelope.self, from: payloadData)
                        lastSequence = max(lastSequence ?? 0, eventEnvelope.event.sequence)
                        lastCursors = (lastCursors ?? UserEventCursors()).updating(
                            family: eventEnvelope.event.family,
                            sequence: eventEnvelope.event.sequence
                        )
                        await handlers.onEvent?(
                            eventEnvelope.event,
                            UserEventDeliveryMetadata(replayed: eventEnvelope.replayed == true)
                        )

                    case "user_events.replay":
                        guard let payload = envelope.payload,
                              let payloadData = try? encoder.encode(payload),
                              let replayEnvelope = try? decoder.decode(UserEventsReplayEnvelope.self, from: payloadData) else {
                            continue
                        }

                        if let replayLastSequence = replayEnvelope.lastSequence {
                            lastSequence = max(lastSequence ?? 0, replayLastSequence)
                        }

                        if let replayCursors = replayEnvelope.cursors {
                            // A legacy replay can omit the Insights cursor. Never move a live family backwards.
                            lastCursors = (lastCursors ?? UserEventCursors()).merging(replayCursors)
                        }

                        await handlers.onReplayCompleted?(
                            UserEventsReplayStatus(
                                cursors: replayEnvelope.cursors,
                                replayedCount: replayEnvelope.replayedCount,
                                lastSequence: replayEnvelope.lastSequence,
                                completed: replayEnvelope.completed == true
                            )
                        )

                    case "ack", "pong", "error":
                        continue

                    default:
                        continue
                    }
                }
            }, onCancel: {
                socket.cancel(with: .goingAway, reason: nil)
            })

            if didReportConnected {
                await handlers.onConnectionStateChanged?(false)
            }

            print("\(logPrefix) session websocket loop ended gracefully deviceId=\(deviceId) sessionId=\(sessionId)")

            if webSocketTask === socket {
                stopHeartbeatLoop(); webSocketTask = nil; self.authorization = nil
            }
            socket.cancel(with: .goingAway, reason: nil)

            return StreamUserEventsResult(lastSequence: lastSequence, cursors: lastCursors)
        } catch {
            if webSocketTask === socket {
                stopHeartbeatLoop(); webSocketTask = nil; self.authorization = nil
            }
            socket.cancel(with: .goingAway, reason: nil)

            if didReportConnected {
                await handlers.onConnectionStateChanged?(false)
            }

            print("\(logPrefix) session websocket loop failed deviceId=\(deviceId) sessionId=\(sessionId) error=\(error.localizedDescription)")

            throw error
        }
    }

    func disconnect() {
        authorization?.dispose(); authorization = nil
        if webSocketTask != nil {
            print("\(logPrefix) closing session websocket deviceId=\(deviceId) sessionId=\(sessionId)")
        }
        stopHeartbeatLoop()
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
    }

    func updateActiveConversation(_ conversationId: String?) async {
        let changed = activeConversationId != conversationId
        activeConversationId = conversationId
        lastInteractionAt = Date()
        try? await sendPresenceMessage(type: "presence.update", force: changed, over: webSocketTask)
    }

    func updatePresenceAppState(_ nextAppState: SessionPresenceAppState) async {
        appState = nextAppState
        if nextAppState == .foreground {
            lastInteractionAt = Date()
        }

        try? await sendPresenceMessage(type: "presence.update", force: true, over: webSocketTask)
    }

    func recordInteraction() async {
        lastInteractionAt = Date()
        try? await sendPresenceMessage(type: "presence.update", force: false, over: webSocketTask)
    }

    private func startHeartbeatLoop(using socket: URLSessionWebSocketTask) {
        stopHeartbeatLoop()
        heartbeatTask = Task { [weak self] in
            guard let self else { return }

            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: self.heartbeatIntervalNanoseconds)
                    try Task.checkCancellation()
                    await self.sendHeartbeatIfNeeded(over: socket)
                } catch {
                    return
                }
            }
        }
    }

    private func stopHeartbeatLoop() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
    }

    private func sendHeartbeatIfNeeded(over socket: URLSessionWebSocketTask) async {
        guard webSocketTask === socket, appState != .background else {
            return
        }

        try? await sendPresenceMessage(type: "presence.heartbeat", force: true, over: socket)
    }

    private func sendPresenceMessage(
        type: String,
        force: Bool,
        over socket: URLSessionWebSocketTask?
    ) async throws {
        guard let socket, webSocketTask === socket else {
            return
        }

        let now = DispatchTime.now().uptimeNanoseconds
        if !force,
           type == "presence.update",
           now - lastPresenceUpdateAt < updateThrottleNanoseconds {
            return
        }

        presenceSequence += 1

        let payload = PresencePayload(
            deviceId: deviceId,
            sessionId: sessionId,
            platform: "ios",
            clientClass: "mobile",
            appState: appState.rawValue,
            activeConversationId: activeConversationId,
            visibilityState: appState == .background ? "hidden" : "visible",
            hasFocus: appState == .foreground,
            lastInteractionAt: ISO8601DateFormatter.withFractionalSeconds.string(from: lastInteractionAt),
            seq: presenceSequence
        )

        try await sendJSON(PresenceEnvelope(type: type, payload: payload), over: socket)
        lastPresenceUpdateAt = now
    }

    private func sendJSON<T: Encodable>(_ value: T, over socket: URLSessionWebSocketTask) async throws {
        let data = try encoder.encode(value)
        guard let string = String(data: data, encoding: .utf8) else {
            throw NetworkError.encodingFailed(NSError(domain: "UserEventsService", code: -1))
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            socket.send(.string(string)) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    private func receiveMessage(from socket: URLSessionWebSocketTask) async throws -> URLSessionWebSocketTask.Message {
        try await withCheckedThrowingContinuation { continuation in
            socket.receive { result in
                continuation.resume(with: result)
            }
        }
    }

    private static func loadOrCreateDeviceId() -> String {
        let defaultsKey = "session.websocket.deviceId"

        if let existing = UserDefaults.standard.string(forKey: defaultsKey), !existing.isEmpty {
            return existing
        }

        let created = UUID().uuidString.lowercased()
        UserDefaults.standard.set(created, forKey: defaultsKey)
        return created
    }
}

extension UserEventCursors {
    func merging(_ other: UserEventCursors) -> UserEventCursors {
        var result = self
        if let value = other.conversation { result = result.updating(family: "conversation", sequence: value) }
        if let value = other.notification { result = result.updating(family: "notification", sequence: value) }
        if let value = other.insight { result = result.updating(family: "insight", sequence: value) }
        return result
    }

    /// Opt in to private invalidations on the existing socket. Earlier servers ignore extra cursor fields.
    var subscription: UserEventCursors {
        .init(conversation: max(conversation ?? 0, 0), notification: max(notification ?? 0, 0),
              insight: max(insight ?? 0, 0))
    }
}

private struct SessionEnvelope: Decodable {
    let type: String
    let payload: JSONValue?
}

private struct UserEventsEventEnvelope: Decodable {
    let replayed: Bool?
    let event: UserEvent
}

private struct UserEventsReplayEnvelope: Decodable {
    let cursors: UserEventCursors?
    let replayedCount: Int?
    let lastSequence: Int?
    let completed: Bool?
    let serverTime: String?
}

private struct UserEventsSubscribeEnvelope: Encodable {
    let type: String
    let payload: UserEventsSubscribePayload
}

private struct UserEventsSubscribePayload: Encodable {
    let afterSequence: Int?
    let cursors: UserEventCursors?
}

private struct PresenceEnvelope: Encodable {
    let type: String
    let payload: PresencePayload
}

private struct PresencePayload: Encodable {
    let deviceId: String
    let sessionId: String
    let platform: String
    let clientClass: String
    let appState: String
    let activeConversationId: String?
    let visibilityState: String?
    let hasFocus: Bool
    let lastInteractionAt: String?
    let seq: Int

    enum CodingKeys: String, CodingKey {
        case deviceId
        case sessionId
        case platform
        case clientClass
        case appState
        case activeConversationId
        case visibilityState
        case hasFocus
        case lastInteractionAt
        case seq
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(deviceId, forKey: .deviceId)
        try container.encode(sessionId, forKey: .sessionId)
        try container.encode(platform, forKey: .platform)
        try container.encode(clientClass, forKey: .clientClass)
        try container.encode(appState, forKey: .appState)
        try container.encode(hasFocus, forKey: .hasFocus)
        try container.encode(seq, forKey: .seq)

        if let activeConversationId {
            try container.encode(activeConversationId, forKey: .activeConversationId)
        } else {
            try container.encodeNil(forKey: .activeConversationId)
        }

        if let visibilityState {
            try container.encode(visibilityState, forKey: .visibilityState)
        } else {
            try container.encodeNil(forKey: .visibilityState)
        }

        if let lastInteractionAt {
            try container.encode(lastInteractionAt, forKey: .lastInteractionAt)
        } else {
            try container.encodeNil(forKey: .lastInteractionAt)
        }
    }
}

private extension ISO8601DateFormatter {
    static let withFractionalSeconds: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}
