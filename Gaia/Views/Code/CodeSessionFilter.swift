import Foundation
import GaiaSDK

/// Filter only the loaded pages. Project membership and archiving remain with SessionOrganizer.
enum CodeSessionFilter: String, CaseIterable {
    case all = "All sessions"
    case attention = "Needs attention"
    case active = "In progress"
    case review = "Ready for review"

    func matches(_ item: CodeSession) -> Bool {
        switch self {
        case .all:
            true
        case .attention:
            item.state == "failed" || item.state == "blocked" ||
                (item.state != "stopped" && item.state != "stopping" && (item.approval != nil || item.question != nil))
        case .active:
            item.isActive
        case .review:
            item.state == "review"
        }
    }

    func apply(to sessions: [CodeSession], search: String) -> [CodeSession] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard self != .all || !term.isEmpty else { return sessions }
        return sessions.filter { item in
            guard matches(item) else { return false }
            return term.isEmpty || [item.title, item.repository, item.branch, item.host, item.model].contains {
                $0.localizedStandardContains(term)
            }
        }
    }
}
