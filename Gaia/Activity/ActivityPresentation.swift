import GaiaSDK
import SwiftUI

/// Keep personal work isolated from device, audio and account credentials.
protocol ActivityServices {
    var activity: ActivityClient { get }
    var insights: InsightsClient { get }
    var workflowsService: WorkflowsService { get }
}

extension ServiceBundle: ActivityServices {}

/// Refetch after a reconnect or a foreground transition, even without a socket hint.
struct ActivityInvalidation: Equatable {
    let phase: ScenePhase
    let connected: Bool
    let sequence: UUID

    @MainActor init(_ phase: ScenePhase, _ session: AppSessionStore) {
        self.phase = phase
        connected = session.isSessionConnected
        sequence = session.activityRefreshID
    }
}

enum ActivityGroup: String, CaseIterable {
    case decision = "Needs you"
    case working = "Working"
    case waiting = "Waiting"
    case paused = "Paused"
    case other = "Other activity"

    init(_ item: ActivityItem) {
        if item.needsYou { self = .decision; return }
        switch item.status {
        case "monitoring", "waiting", "scheduled", "queued": self = .waiting
        case "paused": self = .paused
        case "running", "working", "active": self = .working
        default: self = .other
        }
    }
}

extension ActivityItem {
    var readableDetail: String {
        let prefix = "Wait until "
        guard detail.hasPrefix(prefix),
              let date = InsightClock.date(String(detail.dropFirst(prefix.count))) else { return detail }
        let local = date.formatted(date: .abbreviated, time: .standard)
        let zone = TimeZone.current.abbreviation(for: date) ?? TimeZone.current.identifier
        return "\(prefix)\(local) \(zone)"
    }

    var icon: String {
        switch source {
        case "delegation": return "list.bullet.rectangle"
        case "goal": return "target"
        case "task": return "calendar.badge.clock"
        case "workflow": return "point.3.connected.trianglepath.dotted"
        case "watcher": return "eye"
        case "run": return "bubble.left.and.bubble.right"
        default: return "info.circle"
        }
    }

    var stateLabel: String {
        switch status {
        case "proposed": return "Ready for review"
        case "uncertain": return "Outcome unknown"
        case "review": return "Approval needed"
        default: return status.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    func destination(_ sources: [InsightSource]) -> String {
        var labels = [String]()
        if let projectId {
            labels.append(sources.first { $0.id == "project:" + projectId }?.label ?? "Project")
        }
        if let assistantId {
            labels.append(sources.first { $0.id == "assistant:" + assistantId }?.label ?? "Assistant")
        }
        return labels.isEmpty ? "Personal" : labels.joined(separator: " · ")
    }
}

extension Delegation.Step {
    var repeatsWaitTime: Bool {
        guard kind == "wait", label.hasPrefix("wait "),
              InsightClock.date(String(label.dropFirst(5))) != nil else { return false }
        return detail == "Wait until " + label.dropFirst(5)
    }

    var readableLabel: String {
        if let check = ReleaseCheck(rawValue: kind) {
            let command = label.components(separatedBy: ": ").last ?? label
            if let repository = command.split(separator: " ").dropFirst().first {
                return check.title + " · " + repository
            }
        }
        if let operation = ReleaseOperation(rawValue: kind) {
            let command = label.components(separatedBy: ": ").last ?? label
            if let repository = command.split(separator: " ").dropFirst().first {
                return operation.title + " · " + repository
            }
        }
        if kind == "patch" {
            let check = label.components(separatedBy: ": ").last ?? label
            let fields = check.split(separator: " ")
            if fields.count >= 4, fields[0] == "patch" {
                let gate = dependsOn.map { $0.isEmpty ? "Independent · " : "After " + $0.map(String.init).joined(separator: ", ") + " · " }
                let packages = fields.dropFirst(3).filter { $0.contains("@") }.joined(separator: ", ")
                return (gate ?? "") + "Prepare \(packages) in \(fields[1])"
            }
        }
        let fields = label.split(separator: " ", maxSplits: 2)
        guard fields.count >= 2, String(fields[0]) == kind else { return label }
        switch kind {
        case "wait", "remind":
            guard let time = InsightClock.date(String(fields[1])) else { return label }
            let local = time.formatted(date: .abbreviated, time: .standard)
            let zone = TimeZone.current.abbreviation(for: time) ?? TimeZone.current.identifier
            if kind == "wait" { return "Wait until \(local) \(zone)" }
            return fields.count == 3 ? "Remind me on \(local) \(zone) · \(fields[2])" : label
        case "draft-pr":
            return fields.count == 3 ? "Draft pull request in \(fields[1]) · \(fields[2].replacingOccurrences(of: " ", with: " → "))" : label
        case "appointment":
            guard fields.count == 3, let instant = fields.last?.split(separator: " ").last,
                  let start = InsightClock.date(String(instant)) else { return label }
            return "Check appointment · " + start.formatted(date: .abbreviated, time: .shortened)
        default: return label
        }
    }
}

extension DelegationPermission {
    var label: String {
        switch self {
        case .track: return "Track only"
        case .prepare: return "Prepare privately"
        case .review: return "Ask before changes"
        case .release: return "Authorize this release plan"
        case .selected: return "Allow one reminder"
        }
    }

    var explanation: String {
        switch self {
        case .track: return "Check progress and bring decisions to you. No changes to external services."
        case .prepare: return "Check progress and prepare a private report. Nothing is published."
        case .review: return "Ask before each change. Starting a plan never approves a change."
        case .release:
            return "Review all targets together. After authorization, GAIA can make the listed changes once as checks pass. Pausing or freezing requires new approvals."
        case .selected: return "Approve the final personal reminder when starting. GAIA may schedule it automatically once all checks pass. Pausing or freezing requires approval again."
        }
    }
}

extension DelegationCommand {
    var label: String {
        switch self {
        case .start: return "Start assignment"
        case .authorize: return "Start and authorize reminder"
        case .pause: return "Pause"
        case .resume: return "Resume"
        case .check: return "Check again"
        case .stop: return "Stop assignment"
        case .approve: return "Approve change"
        case .reject: return "Reject and stop"
        case .confirm: return "Confirm step complete"
        case .audit: return "Start daily checks"
        case .acknowledge: return "Acknowledge reminder"
        case .wrongResult: return "Incorrect result"
        case .alreadyResolved: return "Already resolved"
        case .badTiming: return "Bad timing"
        case .wrongContext: return "Wrong context"
        }
    }

    var destructive: Bool { self == .stop || self == .reject }
}

enum ActivityProblem {
    static func denied(_ error: Error) -> Bool {
        switch error {
        case NetworkError.apiError(let status, _, _), NetworkError.httpError(let status, _):
            return [401, 403, 404].contains(status)
        default: return false
        }
    }

    static func message(_ error: Error, writing: Bool = false) -> String {
        if denied(error) { return "This work is unavailable or you no longer have access." }
        switch error {
        case NetworkError.apiError(409, _, _), NetworkError.httpError(409, _):
            return "This work changed. Review the latest version before deciding."
        case NetworkError.apiError(400, let message, _):
            return message ?? "Check the plan and try again."
        case NetworkError.apiError(429, _, _), NetworkError.httpError(429, _):
            return "Too many requests. Wait a moment before refreshing."
        default:
            return writing ? "No confirmation received. Refresh Activity before trying again."
                : "Couldn’t refresh Activity. Check your connection and try again."
        }
    }
}
