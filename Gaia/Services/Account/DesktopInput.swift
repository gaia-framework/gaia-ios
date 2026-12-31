import GaiaSDK
import Foundation

/// One delivery can be in doubt. The recovery request keeps the original input and admission fence.
struct DesktopInputReceipt {
    private(set) var original: [String: JSONValue]?

    mutating func begin(view: DesktopViewBinding, epoch: Int, revision: Int, operation: String, input: JSONValue) throws {
        guard original == nil else { throw NetworkError.invalidResponse }
        var receipt = view.fields
        receipt["source"] = .string("operation")
        receipt["epoch"] = .number(Double(epoch))
        receipt["operationId"] = .string(operation)
        receipt["input"] = input
        receipt["cancelIfUndelivered"] = .bool(true)
        receipt["admissionRevision"] = .number(Double(revision))
        original = receipt
    }

    mutating func resolve(operation: String, result: DesktopReceipt) throws {
        guard let original, original["operationId"] == .string(operation), !result.commandId.isEmpty,
              original["input"]?.objectValue?["action"] == .string(result.action) else { throw NetworkError.invalidResponse }
        self.original = nil
        if !result.success { throw DeviceFormError("The desktop could not perform that action.") }
    }
}

/// One command at a time. After an ambiguous send, only query the original operation.
@MainActor
final class DesktopInput {
    private let service: ComputersService
    private let workspace: String
    private let view: DesktopViewBinding
    private let epoch: Int
    private var socket: URLSessionWebSocketTask?
    private var reader: Task<Void, Never>?
    private var replies: [String: CheckedContinuation<[String: JSONValue], Error>] = [:]
    var disconnected: (() -> Void)?
    private var session: URLSession?
    private(set) var ready = false
    private var receipt = DesktopInputReceipt()
    var uncertain: [String: JSONValue]? { receipt.original }

    init(service: ComputersService, workspace: String, view: DesktopViewBinding, epoch: Int) {
        self.service = service
        self.workspace = workspace
        self.view = view
        self.epoch = epoch
    }

    func matches(_ binding: DesktopViewBinding, epoch: Int) -> Bool {
        self.epoch == epoch && view.viewId == binding.viewId && view.parentRunId == binding.parentRunId && view.generation == binding.generation
    }

    func close() {
        ready = false
        reader?.cancel()
        reader = nil
        let pending = replies
        replies.removeAll()
        for continuation in pending.values { continuation.resume(throwing: NetworkError.invalidResponse) }
        socket?.cancel(with: .goingAway, reason: nil)
        session?.invalidateAndCancel()
        socket = nil
        session = nil
    }

    func connect() async throws {
        close()
        try service.checkAuthority()
        guard let profile = ServerProfile.current, let origin = ServerProfile.httpsOrigin(profile.frontend) else {
            throw NetworkError.invalidURL
        }
        let request = try service.api.makeWebSocketRequest(route: "session", queryItems: [.init(name: "desktopInput", value: "1")],
            headers: ["Origin": origin.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))])
        guard request.url?.scheme == "wss", let access = OAuthCredentialState.shared.snapshot().accessToken,
              request.value(forHTTPHeaderField: "Authorization") == "Bearer \(access)" else { throw NetworkError.missingBearerToken }
        let transport = URLSession(configuration: GaiaNetworkSession.isolatedConfiguration, delegate: GaiaWebSocketDelegate(), delegateQueue: nil)
        let channel = transport.webSocketTask(with: request)
        channel.maximumMessageSize = 65536
        session = transport
        socket = channel
        channel.resume()
        reader = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let message = try await channel.receive()
                    guard let self, self.socket === channel, case .string(let text) = message else { break }
                    try self.service.checkAuthority()
                    let values = try JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8))
                    let id: String
                    switch values["type"] {
                    case .string("desktop.ready"): id = "bind"
                    case .string("desktop.result"):
                        guard let value = values["id"]?.stringValue else { throw NetworkError.invalidResponse }
                        id = value
                    default: throw NetworkError.invalidResponse
                    }
                    self.replies.removeValue(forKey: id)?.resume(returning: values)
                }
            } catch { /* All receive failures disconnect the channel below. */ }
            if let self, self.socket === channel { self.close(); self.disconnected?() }
        }
        let response = try await exchange(["type": .string("bind"), "workspaceId": .string(workspace), "view": .object(view.fields),
                                           "epoch": .number(Double(epoch))], on: channel, seconds: 8)
        guard response["type"] == .string("desktop.ready") else { close(); throw NetworkError.invalidResponse }
        ready = true
    }

    func send(action: String, payload: [String: JSONValue], revision: Int, operation: String = UUID().uuidString) async throws {
        try service.checkAuthority()
        guard ready, let socket, uncertain == nil else { throw NetworkError.invalidResponse }
        let input: JSONValue = .object(["action": .string(action), "payload": .object(payload)])
        let body: [String: JSONValue] = ["operationId": .string(operation), "expectedRevision": .number(Double(revision)), "input": input]
        let requestId = UUID().uuidString
        try receipt.begin(view: view, epoch: epoch, revision: revision, operation: operation, input: input)
        let reply = try await exchange(["type": .string("input"), "id": .string(requestId), "body": .object(body)], on: socket, seconds: 16)
        guard reply["type"] == .string("desktop.result"), reply["id"] == .string(requestId),
              let value = reply["result"] else { throw NetworkError.invalidResponse }
        let result = try JSONDecoder().decode(DesktopReceipt.self, from: JSONEncoder().encode(value))
        try receipt.resolve(operation: operation, result: result)
    }

    func progress(operation: String, point: [String: JSONValue], edges: [[String: JSONValue]], sequence: Int, release: Bool) async throws -> Bool {
        try service.checkAuthority()
        guard ready, let socket, uncertain?["operationId"] == .string(operation) else { return false }
        var body = point
        body["operationId"] = .string(operation)
        body["epoch"] = .number(Double(epoch))
        body["sequence"] = .number(Double(sequence))
        body["release"] = .bool(release)
        body["buttonEdges"] = .array(edges.map(JSONValue.object))
        let reply = try await exchange(["type": .string("drag"), "id": .string(UUID().uuidString), "body": .object(body)], on: socket, seconds: 4)
        return reply["result"]?.objectValue?["accepted"] == .bool(true)
    }

    func recover() async throws {
        try service.checkAuthority()
        guard let uncertain, let operation = uncertain["operationId"]?.stringValue else { return }
        let result: DesktopReceipt = try await service.desktopInputResult(workspace, request: uncertain)
        try service.checkAuthority()
        try receipt.resolve(operation: operation, result: result)
    }

    private func exchange(_ fields: [String: JSONValue], on channel: URLSessionWebSocketTask, seconds: Int) async throws -> [String: JSONValue] {
        let id = fields["id"]?.stringValue ?? "bind"
        let text = String(decoding: try JSONEncoder().encode(fields), as: UTF8.self)
        let timeout = Task {
            try await Task.sleep(for: .seconds(seconds))
            if self.socket === channel { channel.cancel(with: .goingAway, reason: nil) }
        }
        defer { timeout.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            replies[id] = continuation
            Task {
                do { try await channel.send(.string(text)) }
                catch { if self.socket === channel { self.close(); self.disconnected?() } }
            }
        }
    }
}
