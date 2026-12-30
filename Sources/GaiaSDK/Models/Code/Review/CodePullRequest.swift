import Foundation

extension CodeSession {
    var githubChatHead: String? {
        guard state == "review", routine == nil, mergedSha == nil, github == true,
              pullRequest == nil || githubPullRequestURL != nil,
              let review, !review.revision.isEmpty, review.revision == commitRevision,
              let pushed, !pushed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              pushed == commitSha else { return nil }
        return pushed
    }

    /// A response can contain display text. Only canonical GitHub pull request addresses are links.
    public var githubPullRequestURL: URL? {
        github == true ? Self.pullRequestURL(pullRequest) : nil
    }

    static func pullRequestURL(_ pullRequest: String?) -> URL? {
        let pattern = #"^https://github\.com/[a-zA-Z0-9_-]+/[a-zA-Z0-9_.-]+/pull/[1-9][0-9]*\z"#
        guard let pullRequest,
              pullRequest.range(of: pattern, options: .regularExpression) != nil,
              let url = URL(string: pullRequest), url.standardized == url else { return nil }
        return url
    }
}
