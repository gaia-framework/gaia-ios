import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// A dedicated Code credential only. The exchange starts with an anonymous,
/// cookie-free client. No assistant credential, app session or broad client is exposed.
public struct CodeWorkspaceClient: Sendable {
    let api: GaiaClient
    public var apiRoot: String { api.apiRoot }
    public var sessions: CodeSessionsClient {
        CodeSessionsClient(api: api, isPaired: true) {
            try await renewIfDue()
        }
    }
    private let lease: CodeAccessLease
    private let renewal = CodeRenewalGate()
    public func sharesLease(with other: Self) -> Bool { lease === other.lease }
    public var isTrusted: Bool { api is TrustedCodeClient }

    public static func resume(
        device: CodeDevice, onEvent: @escaping @Sendable (CodeDeviceEvent) -> Void = { _ in /* Optional UI notifications for trusted device state changes. */ }
    ) async throws -> Self {
        try await resume(device: device, session: nil, onEvent: onEvent)
    }

    static func resume(device: CodeDevice, session: URLSession?,
                       onEvent: @escaping @Sendable (CodeDeviceEvent) -> Void) async throws -> Self {
        let access = try await device.obtainAccess()
        try Task.checkCancellation()
        let lease = try CodeAccessLease(expiresAt: access.expiresAt, renewable: true)
        try lease.replace(with: access)
        let api = TrustedCodeClient(device: device, lease: lease, session: session, onEvent: onEvent)
        return Self(lease: lease, api: api)
    }

    private init(lease: CodeAccessLease, api: TrustedCodeClient) {
        self.lease = lease
        self.api = api
    }

    /// End use through every copy of this client. The app separately delivers the signed removal.
    public func invalidateLocally() { lease.invalidate() }

    public var expiresAt: String? { lease.current.expiresAt }
    public var expiration: Date? { lease.current.expiration }
    public var renewalDate: Date? { lease.current.renewal }

    public static func checkedEndpoint(_ url: URL) throws -> URL {
        guard let host = url.host?.lowercased(), !host.isEmpty,
            url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
            url.scheme?.lowercased() == "https"
                || (url.scheme?.lowercased() == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host)),
            url.path == CodeRoute.apiRoot, !url.absoluteString.contains("\\")
        else { throw NetworkError.invalidURL }
        return url
    }

    public static func pair(endpoint: URL, code: String) async throws -> Self {
        struct Exchange: Decodable {
            let token: String
            let expiresAt: String
            let renewable: Bool?
        }
        let anonymous = GaiaClient(endpoint: try checkedEndpoint(endpoint), bearerToken: nil)
        let reply: Exchange = try await anonymous.requestJSON(
            CodeRoute.exchange.path, method: .POST,
            payload: ["code": code], requiresAuth: false)
        return try Self(endpoint: endpoint, codeToken: reply.token, expiresAt: reply.expiresAt,
                        session: nil, renewable: reply.renewable == true)
    }

    /// For deployments that provision a Code-only credential directly.
    public init(endpoint: URL, codeToken: String, expiresAt: String? = nil) throws {
        try self.init(endpoint: endpoint, codeToken: codeToken, expiresAt: expiresAt, session: nil)
    }

    init(endpoint: URL, codeToken: String, expiresAt: String?, session: URLSession?,
         renewable: Bool = false, issuedAt: Date = Date()) throws {
        guard !codeToken.isEmpty, codeToken.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw NetworkError.missingBearerToken
        }
        let lease = try CodeAccessLease(expiresAt: expiresAt, renewable: renewable, now: issuedAt)
        self.lease = lease
        api = GaiaClient(
            endpoint: try Self.checkedEndpoint(endpoint), session: session,
            allowsRequest: { $0.path.hasPrefix(CodeRoute.pairedPrefix) },
            captureSession: {
                {
                    if let expiry = lease.current.expiration, expiry <= Date() {
                        throw NetworkError.missingBearerToken
                    }
                }
            },
            bearerToken: { _ in lease.current.expiration.map { $0 <= Date() } == true ? nil : codeToken })
    }

    /// Call from scene activation or direct input. Never call from polling or task progress.
    public func noteForegroundInteraction() { lease.noteForegroundInteraction() }
    public var hasRenewalInput: Bool { lease.hasRenewalInput }

    /// For a trusted device, only fresh foreground input permits another proof.
    /// A lost reply never extends local access or replays the request.
    public func renewIfDue() async throws {
        try Task.checkCancellation()
        if let trusted = api as? TrustedCodeClient {
            try await trusted.refreshIfDue()
        } else {
            try await renewal.perform { try await renewAccess() }
        }
        try Task.checkCancellation()
    }

    private func renewAccess() async throws {
        struct Reply: Decodable {
            let expiresAt: String
            let renewable: Bool
        }
        try Task.checkCancellation()
        guard let previous = lease.beginRenewal() else { return }
        do {
            let reply: Reply = try await api.requestJSON(CodeRoute.renew.path, method: .POST, payload: [String: String]())
            try lease.accept(reply.expiresAt, renewable: reply.renewable, replacing: previous)
        } catch NetworkError.httpError(401, _), NetworkError.apiError(401, _, _),
                NetworkError.httpError(403, _), NetworkError.apiError(403, _, _) {
            lease.invalidate()
            throw NetworkError.missingBearerToken
        } catch {
            lease.retry(previous: previous)
            throw error
        }
    }

    public func logout() async throws {
        defer { lease.invalidate() }
        try await api.requestVoid(CodeRoute.logout.path, method: .POST, payload: [String: String]())
    }

    /// A snapshot shell belongs to this paired credential. Opening can reattach to a live shell.
    /// A debug-only request can return a shared terminal. Use the returned lease’s
    /// debugOnly flag when deciding whether the preview owns the session.
    public func openShell(
        in session: CodeSession, capabilities: CodeCapabilities, debugOnly: Bool = false
    ) async throws -> CodeShell {
        guard capabilities.allowsShell(session) else { throw NetworkError.invalidResponse }
        let lease = try await shell(session.id, ShellRequest(
            op: "open", version: session.version, debugOnly: debugOnly ? true : nil))
        if capabilities.target(id: session.targetId)?.local == true,
            lease.debugOnly != true
        {
            throw NetworkError.invalidResponse
        }
        return lease
    }

    public func readShell(_ lease: CodeShell, sessionID: String) async throws -> CodeShell {
        let snapshot = try await shell(sessionID, ShellRequest(op: "read", id: lease.id))
        guard snapshot.revision == lease.revision, snapshot.sequence >= lease.sequence,
            (snapshot.debugOnly == true) == (lease.debugOnly == true)
        else { throw NetworkError.invalidResponse }
        return snapshot
    }

    public func sendLine(_ line: String, to lease: CodeShell, sessionID: String) async throws -> CodeShell {
        guard lease.debugOnly != true, CodeShell.accepts(line) else { throw NetworkError.invalidResponse }
        return try await shell(sessionID, ShellRequest(op: "line", id: lease.id, sequence: lease.sequence, line: line))
    }

    public func interrupt(_ lease: CodeShell, sessionID: String) async throws -> CodeShell {
        guard lease.debugOnly != true else { throw NetworkError.invalidResponse }
        return try await shell(sessionID, ShellRequest(op: "interrupt", id: lease.id, sequence: lease.sequence))
    }

    public func closeShell(_ lease: CodeShell, sessionID: String) async throws {
        struct Receipt: Decodable { let closed: Bool }
        let receipt: Receipt = try await api.requestJSON(
            "\(CodeRoute.sessions.path)/\(codeSessionSegment(sessionID))/shell",
            method: .POST, payload: ShellRequest(op: "close", id: lease.id))
        guard receipt.closed else { throw NetworkError.invalidResponse }
    }

    private struct ShellRequest: Encodable {
        let op: String
        var id: String?
        var version: Int?
        var debugOnly: Bool?
        var sequence: Int?
        var line: String?
    }

    private func shell(_ sessionID: String, _ request: ShellRequest) async throws -> CodeShell {
        let snapshot: CodeShell = try await api.requestJSON(
            "\(CodeRoute.sessions.path)/\(codeSessionSegment(sessionID))/shell",
            method: .POST, payload: request)
        guard !snapshot.id.isEmpty, !snapshot.revision.isEmpty, snapshot.sequence >= 0,
            request.id == nil || request.id == snapshot.id
        else { throw NetworkError.invalidResponse }
        return snapshot
    }

    public func files(id: String) async throws -> [String] {
        struct Tree: Decodable { let files: [String] }
        let tree: Tree = try await api.requestJSON("\(CodeRoute.sessions.path)/\(codeSessionSegment(id))/tree")
        guard CodePathNode.hasUniquePaths(tree.files) else { throw NetworkError.invalidResponse }
        return tree.files
    }

    public func file(id: String, path: String) async throws -> CodeFile {
        let file: CodeFile = try await api.requestJSON(
            "\(CodeRoute.sessions.path)/\(codeSessionSegment(id))/file",
            queryItems: [URLQueryItem(name: "path", value: path)])
        guard file.path.utf8.elementsEqual(path.utf8), !file.revision.isEmpty else {
            throw NetworkError.invalidResponse
        }
        return file
    }

    public func save(
        _ file: CodeFile, content: String, in session: CodeSession,
        capabilities: CodeCapabilities, requestId: UUID
    ) async throws -> CodeSession {
        struct Change: Encodable {
            let requestId: UUID
            let version: Int
            let path: String
            let revision: String
            let content: String
        }
        guard capabilities.allowsEditing(session) else { throw NetworkError.invalidResponse }
        let edit = Change(
            requestId: requestId, version: session.version, path: file.path,
            revision: file.revision, content: content)
        let result: CodeSession = try await api.requestJSON(
            "\(CodeRoute.sessions.path)/\(codeSessionSegment(session.id))/file",
            method: .POST, payload: edit)
        guard result.version >= session.version else { throw NetworkError.invalidResponse }
        return try sessions.checked(result, id: session.id)
    }

    /// Run one explicitly requested command. Never automatically retry after a lost receipt.
    public func run(
        _ command: String, in session: CodeSession,
        capabilities: CodeCapabilities, requestId: UUID
    ) async throws -> CodeCommandResult {
        struct Command: Encodable {
            let requestId: UUID
            let version: Int
            let command: String
        }
        guard capabilities.allowsCommand(session), !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw NetworkError.invalidResponse }
        let result: CodeCommandResult = try await api.requestJSON(
            "\(CodeRoute.sessions.path)/\(codeSessionSegment(session.id))/terminal",
            method: .POST, payload: Command(requestId: requestId, version: session.version, command: command))
        guard result.session.version >= session.version else {
            throw NetworkError.invalidResponse
        }
        _ = try sessions.checked(result.session, id: session.id)
        return result
    }
}
