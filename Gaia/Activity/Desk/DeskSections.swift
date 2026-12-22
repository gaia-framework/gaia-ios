import GaiaSDK
import Foundation

enum DeskPage: String, CaseIterable {
    case mail = "Mail"
    case people = "People"
    case files = "Files"

    init(kind: DeskKind) {
        switch kind {
        case .contact: self = .people
        case .draft, .send, .organize, .summary: self = .mail
        case .document, .folder, .rename, .move, .copy, .edit, .compare: self = .files
        }
    }
}

struct DeskSections {
    private(set) var pending: [DeskItem] = []
    private(set) var unresolved: [DeskItem] = []
    private(set) var saved: [DeskItem] = []
    private(set) var recent: [DeskItem] = []

    var isEmpty: Bool {
        pending.isEmpty && unresolved.isEmpty && saved.isEmpty && recent.isEmpty
    }

    // Keep the server's order in each group. Unknown outcomes stay visible for recovery.
    init(_ items: [DeskItem], page: DeskPage, filter: String, now: Date = Date()) {
        for item in items where DeskPage(kind: item.input.kind) == page && item.matchesDeskSearch(filter) {
            switch item.status {
            case "pending":
                if let expiry = item.expiration, expiry > now {
                    pending.append(item)
                } else {
                    recent.append(item)
                }
            case "completed" where [.draft, .document].contains(item.input.kind):
                saved.append(item)
            case "completed", "cancelled", "failed":
                recent.append(item)
            default:
                unresolved.append(item)
            }
        }
    }
}

private extension DeskItem {
    func matchesDeskSearch(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        let fields = [input.title, input.kind.title, input.email, input.alias, stateLabel, status]
        return fields.contains { $0?.localizedStandardContains(query) == true }
            || (input.to ?? []).contains { $0.localizedStandardContains(query) }
    }
}
