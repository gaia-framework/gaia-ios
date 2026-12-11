import Foundation
import Network
import XCTest
@testable import Gaia

/// Exercises the real URLSession socket and event dispatch without opening microphone capture.
/// The loopback server deliberately never sends realtime.configured or audio data.
@MainActor final class RealtimeSocketLifecycleTests: XCTestCase {
    private func waitUntil(_ condition: () -> Bool, timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { throw NSError(domain: "RealtimeSocketTests", code: 1) }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func configuration(_ model: String) -> RealtimeSessionClientConfiguration {
        .init(instructions: "  Be brief.  ", toolNames: ["approval_calculator"], voice: "  alloy  ", model: model)
    }

    func testAdaptiveIdentityWithRealtimeGateway() async throws {
        #if targetEnvironment(simulator)
        guard let raw = ProcessInfo.processInfo.environment["GAIA_IDENTITY_VOICE_PORT"], let port = UInt16(raw) else {
            throw XCTSkip("Requires the disposable realtime backend on loopback")
        }
        let startedAt = Date()
        let fixture = try await IdentityVoiceFixture.load(port: port)
        let pcm = fixture.pcm.withUnsafeBytes { buffer in
            stride(from: 0, to: buffer.count, by: 2).map {
                Int16(littleEndian: buffer.loadUnaligned(fromByteOffset: $0, as: Int16.self))
            }
        }
        for chat in [fixture.fresh, fixture.regular] {
            let client = WebSocketManager(capturesDeviceAudio: false)
            defer { client.disconnect() }
            var url = try XCTUnwrap(URLComponents(string: "ws://127.0.0.1:\(port)/realtime"))
            url.queryItems = [.init(name: "platform", value: "openai"), .init(name: "conversationId", value: chat)]
            var ws = URLRequest(url: try XCTUnwrap(url.url))
            ws.setValue("Bearer simulator-fixture", forHTTPHeaderField: "Authorization")
            var heardCaller = false
            var heardReply = false
            var handlers = RealtimeChatEventHandlers()
            handlers.onUserTranscriptCompleted = { text, _ in heardCaller = !text.isEmpty }
            handlers.onRealtimeMessageCompleted = { role, _, _, items, _ in
                if role == "user", !items.isEmpty { heardCaller = true }
                if role == "assistant", !items.isEmpty { heardReply = true }
            }
            handlers.onRealtimeMessageDelta = { text, role, _, _ in
                if role == "assistant", !text.isEmpty { heardReply = true }
            }
            client.connect(with: ws, configuration: .init(instructions: "Acknowledge the caller briefly.",
                           toolNames: [], voice: "marin", model: "gpt-realtime-2.1"), chatEventHandlers: handlers)
            try await waitUntil({ client.isSessionCreated }, timeout: 45)
            for offset in stride(from: 0, to: pcm.count + 48_000, by: 2400) {
                let samples = offset < pcm.count ? Array(pcm[offset..<min(offset + 2400, pcm.count)]) : Array(repeating: 0, count: 2400)
                client.sendAudio(pcm16Array: samples)
                try await Task.sleep(for: .milliseconds(100))
            }
            try await waitUntil({ heardCaller && heardReply }, timeout: 45)
        }
        try await fixture.verifyJournal(port: port, startedAt: startedAt)
        #else
        throw XCTSkip("Requires an isolated iOS Simulator")
        #endif
    }

    func testSelectedModelAndConfigurationSentOncePerSocket() async throws {
        let server = try RealtimeLoopbackFixture(); defer { server.stop() }
        try await waitUntil { server.port != nil }
        let client = WebSocketManager(); defer { client.disconnect() }
        client.connect(with: server.request, configuration: configuration("gpt-realtime-2.1"))
        try await waitUntil { server.configurations.count == 1 }
        let message = try XCTUnwrap(server.configurations.first)
        XCTAssertEqual(message["type"] as? String, "realtime.configure")
        let payload = try XCTUnwrap(message["payload"] as? [String: Any])
        XCTAssertEqual(payload["model"] as? String, "gpt-realtime-2.1")
        XCTAssertEqual(payload["useAudio"] as? Bool, true)
        XCTAssertEqual(payload["instructions"] as? String, "Be brief.")
        XCTAssertEqual(payload["voice"] as? String, "alloy")
        XCTAssertEqual((payload["tools"] as? [[String: String]])?.first?["name"], "approval_calculator")
        server.send(["type": "session.created"])
        server.send(["type": "session.created"])
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(server.configurations.count, 1)
        XCTAssertFalse(client.isSessionCreated, "Provider creation alone must not start microphone capture")
    }

    func testCanonicalEventsReachHandlersAndMalformedIdentityIsIgnored() async throws {
        let server = try RealtimeLoopbackFixture(); defer { server.stop() }
        try await waitUntil { server.port != nil }
        let client = WebSocketManager(); defer { client.disconnect() }
        var created: [String] = []; var interrupted: [String] = []; var deltas: [String] = []
        var handlers = RealtimeChatEventHandlers()
        handlers.onRealtimeItemAdded = { role, metadata in created.append(role + ":" + (metadata.entryId ?? "")) }
        handlers.onRealtimeItemInterrupted = { metadata in interrupted.append(metadata.entryId ?? "") }
        handlers.onRealtimeMessageDelta = { text, _, _, _ in deltas.append(text) }
        client.connect(with: server.request, configuration: configuration("gpt-realtime-2.1"), chatEventHandlers: handlers)
        try await waitUntil { server.configurations.count == 1 }
        server.send(["type": "conversation.entry.created", "entryRole": "assistant"])
        server.send(["type": "conversation.entry.created", "entryRole": "assistant", "entryId": "entry", "turnId": "turn", "sessionId": "session"])
        server.send(["type": "conversation.entry.delta", "entryRole": "assistant", "entryId": "entry", "contentItemId": "content", "delta": "Hello"])
        server.send(["type": "conversation.entry.delta", "entryRole": "assistant", "entryId": "entry", "contentItemId": "content", "delta": " again"])
        server.send(["type": "conversation.entry.interrupted", "entryId": "entry"])
        try await waitUntil { interrupted.count == 1 && deltas.count == 2 }
        XCTAssertEqual(created, ["assistant:entry"])
        XCTAssertEqual(deltas, ["Hello", "Hello again"])
        XCTAssertEqual(interrupted, ["entry"])
        XCTAssertTrue(client.isConnected)
        XCTAssertFalse(client.isSessionCreated)
    }

    func testEndCallPreventsQueuedReconnectAndLateEvents() async throws {
        let server = try RealtimeLoopbackFixture(); defer { server.stop() }
        try await waitUntil { server.port != nil }
        let client = WebSocketManager()
        var entries = 0
        var handlers = RealtimeChatEventHandlers(); handlers.onRealtimeItemAdded = { _, _ in entries += 1 }
        client.connect(with: server.request, configuration: configuration("gpt-realtime-2.1"), chatEventHandlers: handlers)
        try await waitUntil { server.configurations.count == 1 }
        server.dropCurrentConnection()
        try await waitUntil { client.isReconnecting }
        client.disconnect()
        server.send(["type": "conversation.entry.created", "entryRole": "assistant", "entryId": "late"])
        try await Task.sleep(nanoseconds: 1_300_000_000)
        XCTAssertEqual(server.connectionCount, 1, "End must fence the delayed reconnect")
        XCTAssertEqual(entries, 0)
        XCTAssertFalse(client.isConnected)
        XCTAssertFalse(client.isReconnecting)
        XCTAssertFalse(client.isSessionCreated)
        XCTAssertEqual(client.callDuration, 0)
    }

    func testRecoveryResendsSelectedModelOnNewSocket() async throws {
        let server = try RealtimeLoopbackFixture(); defer { server.stop() }
        try await waitUntil { server.port != nil }
        let client = WebSocketManager(); defer { client.disconnect() }
        client.connect(with: server.request, configuration: configuration("gpt-realtime-2.1"))
        try await waitUntil { server.configurations.count == 1 }
        server.dropCurrentConnection()
        try await waitUntil { server.configurations.count == 2 }
        XCTAssertEqual(server.connectionCount, 2)
        XCTAssertEqual(server.configurations.compactMap { ($0["payload"] as? [String: Any])?["model"] as? String },
                       ["gpt-realtime-2.1", "gpt-realtime-2.1"])
        server.send(["type": "session.created"])
        try await waitUntil { !client.isReconnecting && client.isConnected }
        XCTAssertFalse(client.isSessionCreated)
    }

    func testSwitchingCallsFencesOldHandlerAndUsesNewModel() async throws {
        let first = try RealtimeLoopbackFixture(); let second = try RealtimeLoopbackFixture()
        defer { first.stop(); second.stop() }
        try await waitUntil { first.port != nil && second.port != nil }
        let client = WebSocketManager(); defer { client.disconnect() }
        var oldEntries = 0; var newEntries: [String] = []
        var oldHandlers = RealtimeChatEventHandlers(); oldHandlers.onRealtimeItemAdded = { _, _ in oldEntries += 1 }
        client.connect(with: first.request, configuration: configuration("gpt-realtime-2.1"), chatEventHandlers: oldHandlers)
        try await waitUntil { first.configurations.count == 1 }
        client.disconnect()
        var newHandlers = RealtimeChatEventHandlers(); newHandlers.onRealtimeItemAdded = { _, metadata in newEntries.append(metadata.entryId ?? "") }
        client.connect(with: second.request, configuration: configuration("gpt-realtime-2"), chatEventHandlers: newHandlers)
        try await waitUntil { second.configurations.count == 1 }
        first.send(["type": "conversation.entry.created", "entryRole": "assistant", "entryId": "obsolete"])
        second.send(["type": "conversation.entry.created", "entryRole": "assistant", "entryId": "current"])
        try await waitUntil { newEntries.count == 1 }
        XCTAssertEqual(oldEntries, 0)
        XCTAssertEqual(newEntries, ["current"])
        XCTAssertEqual((second.configurations.first?["payload"] as? [String: Any])?["model"] as? String, "gpt-realtime-2")
        XCTAssertTrue(client.isConnected)
    }
}

private final class RealtimeLoopbackFixture: @unchecked Sendable {
    private let queue = DispatchQueue(label: "gaia.tests.realtime.loopback")
    private let lock = NSLock()
    private let listener: NWListener
    private var sockets: [NWConnection] = []
    private var messages: [[String: Any]] = []
    private var readyPort: UInt16?
    private var accepted = 0
    var port: UInt16? { lock.withLock { readyPort } }
    var connectionCount: Int { lock.withLock { accepted } }
    var configurations: [[String: Any]] { lock.withLock { messages.filter { $0["type"] as? String == "realtime.configure" } } }
    var request: URLRequest { URLRequest(url: URL(string: "ws://127.0.0.1:\(port!)/realtime")!) }

    init() throws {
        let options = NWProtocolWebSocket.Options(); options.autoReplyPing = true
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters, on: .any)
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .ready = state { self.lock.withLock { self.readyPort = self.listener.port?.rawValue } }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.lock.withLock { self.sockets.append(connection); self.accepted += 1 }
            connection.start(queue: queue)
            receive(connection)
        }
        listener.start(queue: queue)
    }

    private func receive(_ connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                self.lock.withLock { self.messages.append(json) }
            }
            if error == nil { receive(connection) }
        }
    }

    func send(_ json: [String: Any]) {
        guard let connection = lock.withLock({ sockets.last }),
              let data = try? JSONSerialization.data(withJSONObject: json) else { return }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        connection.send(content: data, contentContext: .init(identifier: "event", metadata: [metadata]),
                        isComplete: true, completion: .contentProcessed { _ in })
    }

    func dropCurrentConnection() { lock.withLock { sockets.last }?.cancel() }
    func stop() {
        listener.cancel()
        let current = lock.withLock { sockets }
        current.forEach { $0.cancel() }
    }
}
