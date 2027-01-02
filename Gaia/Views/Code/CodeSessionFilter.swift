import Foundation
import GaiaCodeReview
import GaiaSDK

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
            item.needsAttention
        case .active:
            item.isActive
        case .review:
            item.state == "review"
        }
    }
}

/// Search the loaded pages once. Only the unfiltered organizer receives the
/// archived matches, so they remain searchable and restorable in Archived.
struct CodeSessionResults {
    private let found: [CodeSession]
    private let visible: [CodeSession]

    init(sessions: [CodeSession], search: String, archive: CodeProjects?) {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        found = term.isEmpty ? sessions : sessions.filter { item in
            [item.title, item.repository, item.branch, item.host, item.model].contains {
                $0.localizedStandardContains(term)
            }
        }
        visible = archive?.unarchivedSessions(in: found) ?? found
    }

    func rows(for filter: CodeSessionFilter) -> [CodeSession] {
        filter == .all ? found : visible.filter(filter.matches)
    }

    func count(_ filter: CodeSessionFilter) -> Int {
        filter == .all ? visible.count : visible.count(where: filter.matches)
    }
}
