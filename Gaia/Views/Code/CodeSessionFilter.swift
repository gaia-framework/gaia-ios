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
    private let assignments: [String: CodeProjects.Assignment]
    private let found: [CodeSession]
    private let visible: [CodeSession]

    init(sessions: [CodeSession], search: String, archive: CodeProjects?, organization: CodeProjects? = nil) {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let newest = CodeSessionsClient.latestSessions(sessions)
        let state = organization ?? archive
        let indexed = Dictionary(uniqueKeysWithValues: (state?.items ?? []).map { ($0.sessionId, $0) })
        assignments = indexed
        let folders = Dictionary(uniqueKeysWithValues: (state?.projects ?? []).map { ($0.id, $0.name) })
        found = term.isEmpty ? newest : newest.filter { item in
            let project = indexed[item.id]?.projectId.flatMap { folders[$0] } ?? ""
            return [item.title, item.repository, item.branch, item.host, item.model, project].contains {
                $0.localizedStandardContains(term)
            }
        }
        visible = archive?.unarchivedSessions(in: found) ?? found
    }

    private func matches(_ filter: CodeSessionFilter, _ item: CodeSession) -> Bool {
        filter == .attention ? item.needsAttention(in: assignments[item.id]) : filter.matches(item)
    }

    func rows(for filter: CodeSessionFilter) -> [CodeSession] {
        filter == .all ? found : visible.filter { matches(filter, $0) }
    }

    func count(_ filter: CodeSessionFilter) -> Int {
        filter == .all ? visible.count : visible.count { matches(filter, $0) }
    }
}
