import Foundation

/// A bounded window. Keep only this page and its cursor trail as the user browses.
/// A legacy server that ignores the limit may supply one unpaged snapshot.
public struct CodeFilePage: Sendable {
    public static let limit = 250
    public static let queryLimit = 512
    public enum Direction: Sendable { case first, previous, next }
    public let query: String
    public let number: Int
    public let paths: [String]
    public let nodes: [CodePathNode]
    public let hasNext: Bool
    public var hasPrevious: Bool { number > 1 }

    /// Expand only the common path for this window. Its children remain
    /// independently navigable, including when all rows share a deep prefix.
    public var commonDirectory: CodePathNode? {
        var rows = nodes
        var folder: CodePathNode?
        while rows.count == 1, let first = rows.first, let children = first.children {
            folder = first
            rows = children
        }
        return folder
    }

    private let session: String
    private let trail: [String]
    private let cursor: String?
    private let legacy: [String]?

    private struct Response: Decodable {
        let files: [String]
        let next: String?
    }

    private init(id: String, query: String, trail: [String], response: Response) throws {
        guard CodePathNode.hasUniquePaths(response.files) else { throw NetworkError.invalidResponse }
        session = id
        self.query = query
        self.trail = trail
        number = trail.count + 1
        cursor = response.next
        if let next = response.next {
            guard !next.isEmpty, next.utf16.count <= 128, !trail.contains(next), !response.files.isEmpty,
                  response.files.count <= Self.limit else { throw NetworkError.invalidResponse }
        }
        if trail.isEmpty, response.next == nil, !query.isEmpty || response.files.count > Self.limit {
            // A legacy endpoint can also ignore q, even for a small checkout.
            let needle = query.lowercased()
            let matches = needle.isEmpty ? response.files : response.files.filter { $0.lowercased().contains(needle) }
            legacy = matches.count > Self.limit ? matches : nil
            paths = Array(matches.prefix(Self.limit))
            hasNext = legacy != nil
        } else {
            guard response.files.count <= Self.limit else { throw NetworkError.invalidResponse }
            legacy = nil
            paths = response.files
            hasNext = response.next != nil
        }
        nodes = query.isEmpty ? CodePathNode.tree(paths: paths) : []
    }

    private init(snapshot: [String], previous: Self, number: Int) {
        query = previous.query
        self.number = number
        session = previous.session
        legacy = snapshot
        trail = []
        cursor = nil
        let offset = (number - 1) * Self.limit
        paths = Array(snapshot.dropFirst(offset).prefix(Self.limit))
        hasNext = offset + paths.count < snapshot.count
        nodes = query.isEmpty ? CodePathNode.tree(paths: paths) : []
    }

    static func load(api: GaiaClient, id: String, query: String, moving direction: Direction, from page: Self?) async throws -> Self {
        try Task.checkCancellation()
        guard query.utf16.count <= queryLimit else { throw NetworkError.invalidURL }
        var trail: [String] = []
        if direction != .first {
            guard let page, page.session.utf8.elementsEqual(id.utf8), page.query.utf8.elementsEqual(query.utf8),
                  direction == .next ? page.hasNext : page.hasPrevious else { throw NetworkError.invalidResponse }
            if let snapshot = page.legacy {
                return Self(snapshot: snapshot, previous: page, number: page.number + (direction == .next ? 1 : -1))
            }
            trail = page.trail
            if direction == .previous { trail.removeLast() }
            else if let next = page.cursor { trail.append(next) }
            else { throw NetworkError.invalidResponse }
        }
        var params = [URLQueryItem(name: "limit", value: String(limit))]
        if !query.isEmpty { params.append(URLQueryItem(name: "q", value: query)) }
        if let cursor = trail.last { params.append(URLQueryItem(name: "cursor", value: cursor)) }
        let response: Response = try await api.requestJSON("\(CodeRoute.sessions.path)/\(codeSessionSegment(id))/tree",
                                                            queryItems: params)
        try Task.checkCancellation()
        let result = try Self(id: id, query: query, trail: trail, response: response)
        try Task.checkCancellation()
        return result
    }
}

public extension CodeWorkspaceClient {
    func filesPage(id: String, query: String = "", moving direction: CodeFilePage.Direction = .first,
                   from page: CodeFilePage? = nil) async throws -> CodeFilePage {
        guard expiration.map({ $0 > Date() }) != false else { throw NetworkError.missingBearerToken }
        return try await CodeFilePage.load(api: api, id: id, query: query, moving: direction, from: page)
    }
}
