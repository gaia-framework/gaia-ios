import GaiaSDK

/// The worker can finish successfully while the lead still needs to review
/// its edits. Keep that outcome separate from the worker's execution status.
enum AgentEditState: Equatable {
    case shared
    case isolated
    case applied
    case imported
    case pending
    case conflict
    case discarded

    init?(_ agent: Specialist) {
        let shared = agent.workspace == "shared"
        guard shared || agent.workspace == "isolated" else { return nil }

        switch agent.integration {
        case "applied":
            self = shared ? .applied : .imported
        case "conflict":
            self = .conflict
        case "discarded":
            self = .discarded
        case "pending":
            self = .pending
        default:
            self = shared ? .shared : .isolated
        }
    }

    var label: String? {
        switch self {
        case .shared, .isolated: nil
        case .applied: "Edits applied"
        case .imported: "Edits imported"
        case .pending: "Awaiting review"
        case .conflict: "Edit conflict"
        case .discarded: "Edits discarded"
        }
    }

    var detail: String {
        switch self {
        case .shared: "Agents work in the task files with revision and approval checks."
        case .isolated: "Edits stay separate until the lead agent imports them."
        case .applied: "The changes are in the task files."
        case .imported: "The lead agent imported these edits."
        case .pending: "The lead agent needs to review these edits."
        case .conflict: "Conflicting changes prevented these edits from being applied."
        case .discarded: "These edits were discarded."
        }
    }

    var symbol: String {
        switch self {
        case .conflict: "exclamationmark.triangle"
        case .pending: "clock"
        case .discarded: "minus.circle"
        case .applied, .imported: "checkmark.circle"
        case .shared, .isolated: "doc"
        }
    }
}
