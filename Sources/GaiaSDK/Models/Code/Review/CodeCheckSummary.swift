extension CodeSession.Review {
    public enum CheckStatus: Equatable, Sendable {
        case noResults
        case passed
        case failed
        case incomplete
    }

    /// Only evidence stored on this review counts. A partial diff affects
    /// publication, independently of whether the recorded tests passed.
    public var checkStatus: CheckStatus {
        guard !checks.isEmpty else { return .noResults }
        if checks.contains(where: { $0.status == "failed" }) { return .failed }
        return checks.allSatisfy { $0.status == "passed" } ? .passed : .incomplete
    }

    public var hasVerifiedChanges: Bool { !truncated && checkStatus == .passed }
}
