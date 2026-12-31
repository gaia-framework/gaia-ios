import GaiaSDK

struct RepositoryChange: Identifiable {
    let action: CodeGitHubRepositories.Action
    let entry: CodeGitHubRepositories.Repository

    init(_ action: CodeGitHubRepositories.Action, _ entry: CodeGitHubRepositories.Repository) {
        self.action = action
        self.entry = entry
    }

    var id: String { "\(action.rawValue)-\(entry.id)" }
    var label: String {
        switch action {
        case .add: "Import"
        case .refresh: "Refresh"
        case .remove: "Remove"
        }
    }

    var title: String { "\(label) \(entry.repository)?" }

    var message: String {
        switch action {
        case .add:
            "The GAIA server will store a copy of this repository and its Git branch history. New tasks start from \(entry.branch) by default. Importing doesn’t start a task."
        case .refresh:
            "Update the server’s copy from GitHub for new tasks. Existing sessions keep their current checkout."
        case .remove:
            "Existing sessions for this import will become unavailable. The repository on GitHub will stay intact."
        }
    }

    var success: String {
        switch action {
        case .add: "Imported \(entry.repository)."
        case .refresh: "Refreshed \(entry.repository) for new tasks."
        case .remove: "Removed \(entry.repository) from GAIA."
        }
    }
}

func repositoryProblem(_ error: Error) -> String {
    switch error {
    case NetworkError.httpError(403, _), NetworkError.apiError(403, _, _):
        "Reconnect GitHub in GAIA Assistant, then reload repositories."
    case NetworkError.httpError(409, _), NetworkError.apiError(409, _, _):
        "The repository changed. Reload and review the latest revision."
    case NetworkError.httpError(422, _), NetworkError.apiError(422, _, _):
        "Check the repository and its default branch, then reload."
    case NetworkError.httpError(502, _), NetworkError.apiError(502, _, _):
        "GitHub is unavailable. Reload when the connection is restored."
    default:
        "Couldn’t confirm the current repositories. Reload before trying again."
    }
}
