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

    public func page(after cursor: String? = nil) async throws -> Page {
        try verify()
        let page: Page = try await api.requestJSON(CodeRoute.sessions.path,
            queryItems: cursor.map { [.init(name: "cursor", value: $0)] } ?? [])
        try verify()
        if let next = page.next, next.isEmpty || next == cursor { throw NetworkError.invalidResponse }
        for item in page.sessions { _ = try checked(item) }
        return page
    }

    public func list() async throws -> [CodeSession] {
        var result = SessionIndex()
        var seen = Set<String>()
        var cursor: String?
        repeat {
            try Task.checkCancellation()
            let value = try await page(after: cursor)
            result.merge(value.sessions)
            cursor = value.next
            if let cursor, !seen.insert(cursor).inserted { throw NetworkError.invalidResponse }
        } while cursor != nil
        return result.entries
    }
}
