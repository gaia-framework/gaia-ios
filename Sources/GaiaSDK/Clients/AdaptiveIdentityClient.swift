import Foundation

/// Access the signed-in account's built-in GAIA or one of its named Assistants.
public struct AdaptiveIdentityClient: Sendable {
    private let api: GaiaClient

    public init(api: GaiaClient) {
        self.api = api
    }

    public func settings(for owner: AdaptiveIdentityOwner) async throws -> AdaptiveIdentitySettings {
        try await api.requestJSON(root(owner))
    }

    public func setMode(
        _ mode: AdaptiveIdentityMode, for owner: AdaptiveIdentityOwner, revision: Int
    ) async throws -> AdaptiveIdentitySettings {
        struct Change: Encodable {
            let mode: AdaptiveIdentityMode
            let revision: Int
        }
        return try await api.requestJSON(root(owner), method: .PUT, payload: Change(mode: mode, revision: revision))
    }

    public func journal(
        for owner: AdaptiveIdentityOwner, query: String? = nil, kind: IdentityJournalKind? = nil,
        projectId: String? = nil, cursor: String? = nil, limit: Int = 30,
        author: IdentityJournalAuthor? = nil, from: Date? = nil, to: Date? = nil, status: IdentityJournalStatus? = nil
    ) async throws -> IdentityJournalPage {
        var items = [URLQueryItem(name: "limit", value: String(limit))]
        for (name, value) in [("query", query), ("kind", kind?.rawValue), ("projectId", projectId), ("cursor", cursor)] {
            if let value, !value.isEmpty { items.append(URLQueryItem(name: name, value: value)) }
        }
        if let author { items.append(.init(name: "author", value: author.rawValue)) }
        if let status { items.append(.init(name: "status", value: status.rawValue)) }
        if let from { items.append(.init(name: "from", value: from.ISO8601Format())) }
        if let to { items.append(.init(name: "to", value: to.ISO8601Format())) }
        return try await api.requestJSON(root(owner) + "/journal", queryItems: items)
    }

    public func profile(for owner: AdaptiveIdentityOwner, projectId: String? = nil) async throws -> [IdentityJournalEntry] {
        let query = projectId.map { [URLQueryItem(name: "projectId", value: $0)] } ?? []
        let result: IdentityJournalPage = try await api.requestJSON(root(owner) + "/profile", queryItems: query)
        return result.entries
    }

    public func changes(
        for owner: AdaptiveIdentityOwner, projectId: String? = nil, cursor: String? = nil
    ) async throws -> IdentityJournalPage {
        var items = [URLQueryItem]()
        if let projectId { items.append(.init(name: "projectId", value: projectId)) }
        if let cursor { items.append(.init(name: "cursor", value: cursor)) }
        return try await api.requestJSON(root(owner) + "/changes", queryItems: items)
    }

    public func shareLesson(_ entry: IdentityJournalEntry, fromAssistant id: String) async throws -> IdentityJournalEntry {
        try await api.requestJSON(entryPath(.assistant(id), entry.id) + "/share", method: .POST,
                                  payload: ["revision": entry.revision])
    }

    public func detail(for owner: AdaptiveIdentityOwner, entryId: String) async throws -> IdentityJournalDetail {
        try await api.requestJSON(entryPath(owner, entryId))
    }

    public func revisions(for owner: AdaptiveIdentityOwner, entryId: String) async throws -> [IdentityJournalEntry] {
        let result: IdentityJournalPage = try await api.requestJSON(entryPath(owner, entryId) + "/revisions")
        return result.entries
    }

    public func update(
        _ entry: IdentityJournalEntry, for owner: AdaptiveIdentityOwner, content: String? = nil,
        pinned: Bool? = nil, retired: Bool? = nil
    ) async throws -> IdentityJournalEntry {
        struct Change: Encodable {
            let revision: Int
            let content: String?
            let pinned: Bool?
            let retired: Bool?
        }
        return try await api.requestJSON(
            entryPath(owner, entry.id), method: .PATCH,
            payload: Change(revision: entry.revision, content: content, pinned: pinned, retired: retired))
    }

    public func removalImpact(for owner: AdaptiveIdentityOwner, entryId: String? = nil) async throws -> IdentityRemovalImpact {
        let path = try entryId.map { try entryPath(owner, $0) } ?? (root(owner) + "/journal")
        return try await api.requestJSON(path + "/impact")
    }

    public func forget(_ entry: IdentityJournalEntry, for owner: AdaptiveIdentityOwner) async throws {
        _ = try await api.request(entryPath(owner, entry.id), method: .DELETE,
                                  queryItems: [.init(name: "revision", value: String(entry.revision))])
    }

    public func reflect(for owner: AdaptiveIdentityOwner, projectId: String?) async throws -> Int {
        struct Receipt: Decodable { let queued: Int }
        let result: Receipt = try await api.requestJSON(root(owner) + "/reflect", method: .POST,
                                                        payload: ["projectId": projectId] as [String: String?])
        return result.queued
    }

    public func resetJournal(for owner: AdaptiveIdentityOwner) async throws {
        _ = try await api.request(root(owner) + "/journal", method: .DELETE)
    }

    private func root(_ owner: AdaptiveIdentityOwner) throws -> String {
        switch owner {
        case .builtIn: return "/me/identity"
        case .assistant(let id): return "/assistants/\(try GaiaOperation.segment(id))/identity"
        }
    }

    private func entryPath(_ owner: AdaptiveIdentityOwner, _ id: String) throws -> String {
        try root(owner) + "/journal/" + GaiaOperation.segment(id)
    }
}
