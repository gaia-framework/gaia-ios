import Foundation

extension CodeSessionsClient {
    public func githubRepositories(capabilities: CodeCapabilities, search: String = "",
                                   page: Int = 1) async throws -> CodeGitHubRepositories {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard capabilities.canManageRepositories, (1...CodeGitHubRepositories.maxPage).contains(page),
              term.utf16.count <= CodeGitHubRepositories.maxSearchLength else { throw NetworkError.invalidResponse }
        var query = [URLQueryItem(name: "page", value: String(page))]
        if !term.isEmpty { query.append(URLQueryItem(name: "q", value: term)) }
        try verify()
        let result: CodeGitHubRepositories = try await api.requestJSON(CodeRoute.githubRepositories.path, queryItems: query)
        try Task.checkCancellation()
        try verify()
        try result.validate(requestedPage: page)
        return result
    }

    /// Imports pin the selected repository identity. Refresh and removal pin the reviewed revision.
    public func manageGitHubRepository(_ action: CodeGitHubRepositories.Action,
                                       repository: CodeGitHubRepositories.Repository,
                                       in current: CodeGitHubRepositories, capabilities: CodeCapabilities) async throws {
        struct Request: Encodable {
            let action: String
            let repository: String?
            let repositoryId: String?
            let targetId: String?
            let revision: String?
        }
        struct Result: Decodable { let ok: Bool }
        guard capabilities.canManageRepositories, current.permits(action, repository: repository) else {
            throw NetworkError.invalidResponse
        }
        try current.validate(requestedPage: current.page)
        let adding = action == .add
        let payload = Request(action: action.rawValue, repository: adding ? repository.repository : nil,
                              repositoryId: adding ? repository.id : nil,
                              targetId: adding ? nil : repository.targetId, revision: adding ? nil : repository.revision)
        try verify()
        try await prepareWrite()
        try Task.checkCancellation()
        try verify()
        let result: Result = try await api.requestJSON(CodeRoute.githubRepositories.path, method: .POST,
                                                       body: JSONEncoder().encode(payload))
        try verify()
        guard result.ok else { throw NetworkError.invalidResponse }
    }
}
