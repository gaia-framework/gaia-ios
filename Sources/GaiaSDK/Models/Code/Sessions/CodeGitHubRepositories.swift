import Foundation

/// GitHub sources visible through the current Assistant account, scoped to this Code deployment.
public struct CodeGitHubRepositories: Decodable, Sendable {
    public struct Repository: Decodable, Identifiable, Equatable, Sendable {
        public let repository: String
        public let repositoryId: String
        public let branch: String
        public let isPrivate: Bool
        public let targetId: String?
        public let revision: String?
        public let updatedAt: String?
        public var id: String { repositoryId }

        private enum CodingKeys: String, CodingKey {
            case repository, repositoryId, branch, targetId, revision, updatedAt
            case isPrivate = "private"
        }

        fileprivate var valid: Bool {
            let parts = repository.split(separator: "/", omittingEmptySubsequences: false)
            return parts.count == 2 && parts.allSatisfy { !$0.isEmpty }
                && !repositoryId.isEmpty && repositoryId.utf8.allSatisfy { (48...57).contains($0) }
                && !branch.isEmpty
        }

        fileprivate var imported: Bool {
            guard let revision, [40, 64].contains(revision.utf8.count),
                  revision.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return false }
            return targetId?.isEmpty == false && updatedAt?.isEmpty == false
        }
    }

    public enum Action: String, Sendable { case add = "import", refresh, remove }
    public static let maxPage = 1000
    public static let maxSearchLength = 100
    public let connected: Bool
    public let imported: [Repository]
    public let available: [Repository]
    public let page: Int
    public let hasMore: Bool
    public let limit: Int

    func validate(requestedPage: Int) throws {
        guard page == requestedPage, limit >= 0,
              Set(imported.map(\.id)).count == imported.count,
              Set(imported.compactMap(\.targetId)).count == imported.count,
              Set(available.map(\.id)).count == available.count,
              imported.allSatisfy({ $0.valid && $0.imported }),
              available.allSatisfy({ $0.valid && $0.targetId == nil && $0.revision == nil }) else {
            throw NetworkError.invalidResponse
        }
    }

    public func permits(_ action: Action, repository: Repository) -> Bool {
        switch action {
        case .add:
            connected && imported.count < limit && available.contains(repository)
                && !imported.contains { $0.id == repository.id }
        case .refresh: connected && imported.contains(repository)
        case .remove: imported.contains(repository)
        }
    }
}
