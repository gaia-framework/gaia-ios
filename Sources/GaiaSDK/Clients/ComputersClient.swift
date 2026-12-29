import Foundation

open class ComputersClient: @unchecked Sendable {
    private let api: GaiaClient
    private let verify: @Sendable () throws -> Void

    public init(client: GaiaClient, verify: @escaping @Sendable () throws -> Void) {
        api = client
        self.verify = verify
    }

    public func checkAuthority() throws {
        try Task.checkCancellation()
        try verify()
    }

    /// Read a single owner-scoped page. The cursor can be passed back unchanged.
    public func list(conversation: String? = nil, cursor: String? = nil, limit: Int? = nil) async throws -> ComputerInventory {
        try checkAuthority()
        var query = [URLQueryItem]()
        if let conversation { query.append(URLQueryItem(name: "conversationId", value: conversation)) }
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        if let limit { query.append(URLQueryItem(name: "limit", value: String(limit))) }
        let page: ComputerInventory = try await api.requestJSON(GaiaOperation.computersList.path, queryItems: query)
        try checkAuthority()
        return page
    }

    public func inventory(conversation: String? = nil) async throws -> ComputerInventory {
        var page = try await list(conversation: conversation, limit: 100)
        var result = page
        var computers = page.computers
        var seen = Set<String>()
        while let cursor = page.nextCursor {
            try Task.checkCancellation()
            guard seen.insert(cursor).inserted else { throw NetworkError.invalidResponse }
            page = try await list(conversation: conversation, cursor: cursor, limit: 100)
            computers.append(contentsOf: page.computers)
        }
        var ids = Set<String>()
        try checkAuthority()
        result.nextCursor = nil
        result.computers = computers.filter { ids.insert($0.id).inserted }
        return result
    }

    /// Resolve the owner's primary personal Computer record without starting its VM.
    public func personal() async throws -> ExecutionComputer {
        let page = try await list(limit: 1)
        guard let profile = page.personalProfile?.id ?? page.personalProfiles?.first(where: { $0.primary == true })?.id else {
            throw PersonalComputerError.unavailable
        }
        return try await createComputer(name: "My Computer", profile: profile)
    }

    public enum PersonalComputerError: LocalizedError {
        case unavailable
        public var errorDescription: String? { "This server has no personal Computer profile." }
    }

    public func inspect(_ computer: ExecutionComputer) async throws -> ExecutionComputer {
        let updated = try await inspect(id: computer.id)
        guard updated.userId == computer.userId else { throw NetworkError.invalidResponse }
        return updated
    }

    public func inspect(id: String) async throws -> ExecutionComputer {
        try checkAuthority()
        let operation = try GaiaOperation.computersInspect(computerId: id)
        let result: ExecutionComputer = try await api.requestJSON(operation.path)
        try checkAuthority()
        guard result.id == id else { throw NetworkError.invalidResponse }
        return result
    }

    public func create(name: String, profile: String?) async throws {
        _ = try await createComputer(name: name, profile: profile)
    }

    public func createComputer(name: String, profile: String? = nil) async throws -> ExecutionComputer {
        try checkAuthority()
        var body = ["name": name]
        body["profileId"] = profile
        let operation = GaiaOperation.computersCreate
        let result: ExecutionComputer = try await api.requestJSON(operation.path, method: operation.method, payload: body)
        try checkAuthority()
        return result
    }

    public struct Preference: Decodable, Sendable {
        public let computerId: String?
        public let conversationId: String?
    }

    public func preference(_ computer: String?, conversation: String? = nil) async throws {
        _ = try await setPreference(computer, conversation: conversation)
    }

    public func setPreference(_ computer: String?, conversation: String? = nil) async throws -> Preference {
        try checkAuthority()
        var body: [String: JSONValue] = ["computerId": computer.map(JSONValue.string) ?? .null]
        body["conversationId"] = conversation.map(JSONValue.string)
        let operation = GaiaOperation.computersSetPreference
        let result: Preference = try await api.requestJSON(operation.path, method: operation.method, payload: body)
        try checkAuthority()
        return result
    }

    public struct WorkspacePage: Decodable, Sendable {
        public let workspaces: [ComputerWorkspace]
        public let nextCursor: String?
    }

    public func workspaces(_ computer: ExecutionComputer, cursor: String? = nil) async throws -> WorkspacePage {
        try await workspaces(computerId: computer.id, cursor: cursor)
    }

    public func workspaces(computerId: String, cursor: String? = nil, limit: Int? = nil) async throws -> WorkspacePage {
        try checkAuthority()
        var query = cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? []
        if let limit { query.append(URLQueryItem(name: "limit", value: String(limit))) }
        let operation = try GaiaOperation.computersWorkspaces(computerId: computerId)
        let page: WorkspacePage = try await api.requestJSON(operation.path, queryItems: query)
        try checkAuthority()
        return page
    }

    public func segment(_ id: String) throws -> String {
        try GaiaOperation.segment(id)
    }

    public func workspace(_ id: String) async throws -> ComputerWorkspace {
        try checkAuthority()
        let result: ComputerWorkspace = try await api.requestJSON("/workspaces/runs/" + segment(id),
            headers: ["Accept": "application/vnd.gaia.workspace.v2+json, application/json;q=0.9"])
        try checkAuthority()
        guard result.id == id else { throw NetworkError.invalidResponse }
        return result
    }

    public struct Operation: Codable, Sendable {
        public let action: String
        public let operationId: String

        public init(action: String, operationId: String) {
            self.action = action
            self.operationId = operationId
        }
    }

    public func submitOperation(_ operation: Operation, computerId: String, owner: String) async throws {
        _ = try await operate(operation, computerId: computerId, owner: owner)
    }

    public func operate(_ operation: Operation, computerId: String, owner: String) async throws -> ExecutionComputer? {
        try checkAuthority()
        let result: ExecutionComputer? = try await api.requestJSON("/computers/\(segment(computerId))/operations",
            method: .POST, payload: operation)
        try checkAuthority()
        guard operation.action == "delete" ? result == nil : result?.id == computerId && result?.userId == owner else {
            throw NetworkError.invalidResponse
        }
        return result
    }

    private func desktop(_ workspace: String) throws -> String {
        try checkAuthority()
        return "/workspaces/runs/" + (try segment(workspace)) + "/gui"
    }

    public func desktopPerformance(_ workspace: String, view: DesktopViewBinding) async throws -> DesktopPerformance {
        try await api.requestJSON(desktop(workspace) + "/performance", method: .POST, payload: view)
    }

    public func desktopControl(_ workspace: String, view: DesktopViewBinding) async throws -> DesktopAuthority {
        try await api.requestJSON(desktop(workspace) + "/control", queryItems: view.query)
    }

    public func changeDesktopControl(_ workspace: String, view: DesktopViewBinding, returnToRun: Bool, revision: Int?) async throws -> DesktopAuthority {
        var body = view.fields
        body["target"] = .string(returnToRun ? "run" : "human")
        body["expectedRevision"] = revision.map { .number(Double($0)) } ?? .null
        return try await api.requestJSON(desktop(workspace) + "/control", method: .POST, payload: body)
    }

    public func desktopScreenshot(_ workspace: String, view: DesktopViewBinding, operationId: String) async throws -> DesktopScreenshot {
        var body = view.fields
        body["operationId"] = .string(operationId)
        return try await api.requestJSON(desktop(workspace) + "/screenshot", method: .POST, payload: body)
    }

    public func desktopInputResult(_ workspace: String, request: [String: JSONValue]) async throws -> DesktopReceipt {
        try await api.requestJSON(desktop(workspace) + "/input/result", method: .POST, payload: request)
    }

    public func desktopVideo(_ workspace: String, view: DesktopViewBinding, rate: Int) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        let accept = "application/vnd.gaia.vp8" + (rate == 12 ? "" : "; fps=\(rate)") + "; q=1, application/vnd.gaia.livekit+ndjson"
        return try await api.openStream(desktop(workspace) + "/video", headers: ["Accept": accept, "Content-Type": "application/json"],
            method: .POST, body: JSONEncoder().encode(view), timeoutInterval: 15)
    }
}
