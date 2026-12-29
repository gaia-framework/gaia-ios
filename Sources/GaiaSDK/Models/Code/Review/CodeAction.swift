import Foundation

public enum CodeAction: String, Sendable, Encodable, Identifiable, CaseIterable {
    case comment, rerun, commit, push, draft, snapshot, recover
    public var requiresPairing: Bool { self == .snapshot || self == .recover }
    public func accepts(body: String?) -> Bool {
        switch self {
        case .comment, .commit, .draft:
            guard let body, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            if self == .draft {
                return body.utf16.count <= 200 && body.rangeOfCharacter(from: .newlines) == nil
            }
            return body.utf16.count <= (self == .comment ? 4000 : 500)
        case .push, .rerun, .snapshot, .recover:
            return body == nil
        }
    }

    public func revision(for session: CodeSession) -> String? {
        self == .snapshot ? session.interruptedBase : session.review?.revision
    }
    public var id: String { rawValue }
}
