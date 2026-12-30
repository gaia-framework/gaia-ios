import Foundation

public enum CodeAction: String, Sendable, Encodable, Identifiable, CaseIterable {
    case comment, rerun, commit, push, draft, ready, merge, snapshot, recover

    public var publishes: Bool { self == .push || self == .draft || self == .ready || self == .merge }
    public var requiresPairing: Bool { self == .snapshot || self == .recover }
    public func accepts(body: String?) -> Bool {
        switch self {
        case .comment, .commit, .draft:
            guard let body, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            if self == .draft {
                return body.utf16.count <= 200 && body.rangeOfCharacter(from: .newlines) == nil
            }
            return body.utf16.count <= (self == .comment ? 4000 : 500)
        case .merge:
            guard let body else { return false }
            return !body.isEmpty && body.utf8.count <= 128 && body.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
        case .push, .ready, .rerun, .snapshot, .recover:
            return body == nil
        }
    }

    public func accepts(body: String?, for session: CodeSession) -> Bool {
        accepts(body: body) && (self != .merge || body?.utf8.elementsEqual(session.branch.utf8) == true)
    }

    public func revision(for session: CodeSession) -> String? {
        self == .snapshot ? session.interruptedBase : session.review?.revision
    }
    public var id: String { rawValue }
}
