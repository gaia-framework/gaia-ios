import Foundation

extension CodeSessionsClient {
    public struct Page: Decodable, Sendable {
        public let sessions: [CodeSession]
        public let next: String?

        public func appending(to previous: [CodeSession]) -> [CodeSession] {
            var items = SessionIndex()
            items.merge(previous)
            items.merge(sessions)
            return items.entries
        }
    }

    public static func latestSessions(_ sessions: [CodeSession]) -> [CodeSession] {
        var items = SessionIndex()
        items.merge(sessions)
        return items.entries
    }

    /// Preserve first-seen order across pages. Only newer snapshots replace a row.
    private struct SessionIndex {
        private(set) var entries = [CodeSession]()
        private var positions = [String: Int]()

        mutating func merge(_ sessions: [CodeSession]) {
            for item in sessions {
                if let i = positions[item.id] {
                    if item.supersedes(entries[i]) { entries[i] = item }
                } else {
                    positions[item.id] = entries.count
                    entries.append(item)
                }
            }
        }
    }

    /// Preserve the single-argument function reference used by sidebar refresh callbacks.
    public func page(after cursor: String? = nil) async throws -> Page {
        try await page(after: cursor, origin: nil)
    }

    public func page(after cursor: String? = nil, origin: String?) async throws -> Page {
        try verify()
        var query = [URLQueryItem]()
        if let origin {
            guard !isPaired, CodeChatBinding(origin: origin) != nil else { throw NetworkError.invalidResponse }
            query.append(.init(name: "origin", value: origin))
        }
        if let cursor { query.append(.init(name: "cursor", value: cursor)) }
        let page: Page = try await api.requestJSON(CodeRoute.sessions.path, queryItems: query)
        try verify()
        if let next = page.next, next.isEmpty || next == cursor { throw NetworkError.invalidResponse }
        let scoped = origin.map { id in
            page.sessions.filter { $0.origin?.utf8.elementsEqual(id.utf8) == true }
        } ?? page.sessions
        for item in scoped { _ = try checked(item) }
        return Page(sessions: scoped, next: page.next)
    }

    public func list() async throws -> [CodeSession] {
        try await list(origin: nil)
    }

    public func list(origin: String?) async throws -> [CodeSession] {
        var result = SessionIndex()
        var seen = Set<String>()
        var cursor: String?
        repeat {
            try Task.checkCancellation()
            let value = try await page(after: cursor, origin: origin)
            result.merge(value.sessions)
            cursor = value.next
            if let cursor, !seen.insert(cursor).inserted { throw NetworkError.invalidResponse }
        } while cursor != nil
        return result.entries
    }
}
