import Foundation

extension CodeWorkspaceClient {
    public func sharedBrowser(session: CodeSession, catalog: CodeCapabilities) throws -> CodeSharedBrowserClient {
        guard catalog.allowsBrowser(session) else { throw NetworkError.invalidResponse }
        return try CodeSharedBrowserClient(workspace: self, sessionID: session.id)
    }
}

public enum CodeBrowserAction: Equatable, Sendable {
    case takeover, release
    case click(x: Int, y: Int)
    case input(CodeBrowserInput)
    case navigate(String), newTab(String)
    case selectTab(String), closeTab(String)
}

/// Paired access only. Even a transport failure must never replay a user gesture.
public struct CodeSharedBrowserClient: Sendable {
    private let workspace: CodeWorkspaceClient
    private let path: String

    fileprivate init(workspace: CodeWorkspaceClient, sessionID: String) throws {
        self.workspace = workspace
        path = "\(CodeRoute.sessions.path)/\(try codeSessionSegment(sessionID))/browser"
    }

    public func list() async throws -> CodeBrowserDiscovery {
        let reply: CodeBrowserDiscovery = try await send(.init(op: "list"))
        guard Set(reply.targets.map(\.id)).count == reply.targets.count else { throw NetworkError.invalidResponse }
        try reply.session?.validate()
        return reply
    }

    public func open(
        target: CodeBrowserTarget, address: String?, viewport: CodeBrowserViewport
    ) async throws -> CodeBrowserSession {
        guard target.supported, viewport == CodeBrowserViewport(width: viewport.width, height: viewport.height)
        else { throw NetworkError.invalidResponse }
        var request = BrowserRequest(op: "open", targetId: target.id)
        if target.initialAddress != nil {
            let input = address ?? target.initialAddress ?? ""
            guard target.accepts(input) else { throw NetworkError.invalidResponse }
            request.address = input
        } else if address != nil {
            throw NetworkError.invalidResponse
        }
        request.width = viewport.width
        request.height = viewport.height
        let reply: CodeBrowserSession = try await send(request)
        try reply.validate()
        guard reply.targetId == target.id, reply.kind == target.kind else { throw NetworkError.invalidResponse }
        return reply
    }

    public func read(_ session: CodeBrowserSession) async throws -> CodeBrowserSession {
        try await snapshot(.init(op: "read", id: session.id), current: session)
    }

    public func perform(
        _ action: CodeBrowserAction, in session: CodeBrowserSession, target: CodeBrowserTarget?
    ) async throws -> CodeBrowserSession {
        let request = try BrowserRequest(action: action, session: session, target: target)
        return try await snapshot(request, current: session)
    }

    public func close(_ session: CodeBrowserSession) async throws {
        struct Reply: Decodable { let closed: Bool }
        guard session.allows("close") else { throw NetworkError.invalidResponse }
        let reply: Reply = try await send(.init(op: "close", id: session.id, version: session.version))
        guard reply.closed else { throw NetworkError.invalidResponse }
    }

    private func snapshot(_ request: BrowserRequest, current: CodeBrowserSession) async throws -> CodeBrowserSession {
        let reply: CodeBrowserSession = try await send(request)
        try reply.validate()
        guard reply.id == current.id, reply.version >= current.version,
              reply.targetId == current.targetId, reply.kind == current.kind else {
            throw NetworkError.invalidResponse
        }
        return reply
    }

    private func send<Result: Decodable>(_ request: BrowserRequest) async throws -> Result {
        try await workspace.renewIfDue()
        try Task.checkCancellation()
        return try await workspace.api.requestJSON(path, method: .POST, payload: request)
    }
}

private struct BrowserRequest: Encodable {
    let op: String
    var id: String?
    var version: Int?
    var targetId: String?
    var address: String?
    var width: Int?
    var height: Int?
    var x: Int?
    var y: Int?
    var deltaX: Int?
    var deltaY: Int?
    var key: String?
    var text: String?
    var tabId: String?
}

extension BrowserRequest {
    init(action: CodeBrowserAction, session: CodeBrowserSession, target: CodeBrowserTarget?) throws {
        switch action {
        case .takeover: op = "takeover"
        case .release: op = "release"
        case .click(let x, let y):
            op = "click"
            self.x = x
            self.y = y
        case .navigate(let address), .newTab(let address):
            guard target?.id == session.targetId, target?.kind == session.kind, target?.accepts(address) == true
            else { throw NetworkError.invalidResponse }
            op = action == .navigate(address) ? "navigate" : "newTab"
            self.address = address
        case .selectTab(let id), .closeTab(let id):
            guard session.tabs.contains(where: { $0.id == id }) else { throw NetworkError.invalidResponse }
            op = action == .selectTab(id) ? "selectTab" : "closeTab"
            tabId = id
        case .input(let input):
            switch input {
            case .back: op = "back"
            case .forward: op = "forward"
            case .reload: op = "reload"
            case .key(let key):
                guard CodeBrowserInput.acceptsKey(key) else { throw NetworkError.invalidResponse }
                op = "key"
                self.key = key
            case .text(let text):
                guard CodeBrowserInput.textChunks(text)?.count == 1 else { throw NetworkError.invalidResponse }
                op = "text"
                self.text = text
            case .resize(let viewport):
                guard viewport == CodeBrowserViewport(width: viewport.width, height: viewport.height)
                else { throw NetworkError.invalidResponse }
                op = "resize"
                width = viewport.width
                height = viewport.height
            case .scroll(let x, let y, let dx, let dy):
                guard (-1200...1200).contains(dx), (-1200...1200).contains(dy), dx != 0 || dy != 0 else {
                    throw NetworkError.invalidResponse
                }
                op = "scroll"
                self.x = x
                self.y = y
                deltaX = dx
                deltaY = dy
            }
        }
        if let x, let y {
            guard (0..<session.width).contains(x), (0..<session.height).contains(y) else {
                throw NetworkError.invalidResponse
            }
        }
        guard session.allows(op) else { throw NetworkError.invalidResponse }
        id = session.id
        version = session.version
    }
}
