import Foundation

public final class ProjectsClient: Sendable {
    private let api: GaiaClient
    private let captureAccount: @Sendable () -> (@Sendable () throws -> Void)

    public init(api: GaiaClient, captureAccount: (@Sendable () -> (@Sendable () throws -> Void))? = nil) {
        self.api = api
        self.captureAccount = captureAccount ?? { api.cancellationCheck() }
    }

    public func list() async throws -> [GaiaProject] { try await api.requestJSON("/projects") }

    public func save(_ original: GaiaProject?, name: String, instructions: String, mode: String, assistant: String?)
        async throws -> GaiaProject
    {
        var body: [String: JSONValue] = ["name": .string(name), "instructions": .string(instructions)]
        if let original {
            body["expectedRevision"] = .number(Double(original.revision))
            if mode != original.memoryMode { body["memoryMode"] = .string(mode) }
            body["defaultAssistantId"] = assistant.map(JSONValue.string) ?? .null
            return try await api.requestJSON("/projects/\(original.id)", method: .PATCH, payload: body)
        }
        body["memoryMode"] = .string(mode)
        body["defaultAssistantId"] = assistant.map(JSONValue.string)
        return try await api.requestJSON("/projects", method: .POST, payload: body)
    }

    public func pin(_ project: GaiaProject) async throws {
        try await api.requestVoid(
            "/projects/\(project.id)", method: .PATCH,
            payload: [
                "pinned": JSONValue.bool(!project.pinned), "expectedRevision": .number(Double(project.revision)),
            ])
    }

    public func delete(_ project: GaiaProject) async throws {
        _ = try await api.request("/projects/\(project.id)", method: .DELETE)
    }

    public func chats() async throws -> [ProjectChat] {
        struct Page: Decodable { let conversations: [ProjectChat] }
        let page: Page = try await api.requestJSON("/conversations")
        return page.conversations
    }

    public func move(_ chat: ProjectChat, to project: GaiaProject?) async throws {
        try await api.requestVoid(
            "/projects/conversations/\(chat.id)", method: .PUT,
            payload: [
                "projectId": project.map { JSONValue.string($0.id) } ?? .null
            ])
    }

    public static func chatBody(_ project: GaiaProject, model: String, assistant: JSONValue?) -> [String: JSONValue] {
        var body: [String: JSONValue] = [
            "projectId": .string(project.id), "title": .string("New chat"), "model": .string(model),
        ]
        body["assistantId"] = assistant
        return body
    }

    public func createChat(_ project: GaiaProject, model: String, assistant: JSONValue?) async throws -> ProjectChat {
        try await api.requestJSON(
            "/conversations", method: .POST, payload: Self.chatBody(project, model: model, assistant: assistant))
    }

    public func memories(_ project: GaiaProject) async throws -> [ProjectEntry] {
        struct Memory: Decodable { let id: String; let content: String }
        struct Page: Decodable { let memories: [Memory]; let nextCursor: String? }
        let verify = captureAccount()
        var entries = [ProjectEntry]()
        var cursor: String?
        var seen = Set<String>()
        repeat {
            try Task.checkCancellation()
            try verify()
            var query = [URLQueryItem(name: "projectId", value: project.id), URLQueryItem(name: "limit", value: "100")]
            if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
            let page: Page = try await api.requestJSON("/memories", queryItems: query)
            try Task.checkCancellation()
            try verify()
            entries += page.memories.map { ProjectEntry(id: $0.id, title: $0.content, status: nil) }
            cursor = page.nextCursor
            if let cursor, !seen.insert(cursor).inserted { throw NetworkError.invalidResponse }
        } while cursor != nil
        return entries
    }

    public func addMemory(_ text: String, project: GaiaProject) async throws {
        try await api.requestVoid("/memories", method: .POST, payload: ["projectId": project.id, "memory": text])
    }

    public func documents(_ project: GaiaProject) async throws -> [ProjectEntry] {
        struct Document: Decodable { let id: String; let sourceName: String?; let status: String; let originalAvailable: Bool; let errorCode: String? }
        struct Page: Decodable { let items: [Document]; let hasMore: Bool }
        let verify = captureAccount()
        var entries = [ProjectEntry]()
        while true {
            try Task.checkCancellation()
            try verify()
            let page: Page = try await api.requestJSON("/embeddings/documents", queryItems: [
                URLQueryItem(name: "projectId", value: project.id), URLQueryItem(name: "offset", value: String(entries.count))
            ])
            try Task.checkCancellation()
            try verify()
            entries += page.items.map { ProjectEntry(id: $0.id, title: $0.sourceName ?? "Reference", status: $0.status, originalAvailable: $0.originalAvailable, errorCode: $0.errorCode) }
            if !page.hasMore || page.items.isEmpty { return entries }
        }
    }

    private func path(_ entry: ProjectEntry, document: Bool) -> String {
        (document ? "/embeddings/documents/" : "/memories/") + entry.id
    }

    public func move(_ entry: ProjectEntry, document: Bool, to destination: String?) async throws {
        try await api.requestVoid(path(entry, document: document) + "/project", method: .PUT,
                                  payload: ["projectId": destination.map(JSONValue.string) ?? .null])
    }

    public func delete(_ entry: ProjectEntry, document: Bool) async throws {
        _ = try await api.request(path(entry, document: document), method: .DELETE)
    }

    public func download(_ entry: ProjectEntry) async throws -> Data {
        try await api.request(path(entry, document: true) + "/content").0
    }

    public func retry(_ entry: ProjectEntry) async throws {
        _ = try await api.request(path(entry, document: true) + "/retry", method: .POST)
    }

    public static let maximumDocumentBytes = 20 * 1024 * 1024

    public static func documentContentType(for fileName: String) throws -> String {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "pdf": return "application/pdf"
        case "md": return "text/markdown"
        case "txt": return "text/plain"
        default: throw CocoaError(.fileReadUnsupportedScheme)
        }
    }

    public func upload(_ bytes: Data, fileName: String, project: GaiaProject) async throws {
        _ = try await api.embeddings.upload(bytes, fileName: fileName, requestId: nil, projectId: project.id)
    }
}
