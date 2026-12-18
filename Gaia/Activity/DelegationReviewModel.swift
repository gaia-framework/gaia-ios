import GaiaSDK
import SwiftUI

@MainActor
final class DelegationReviewModel: ObservableObject {
    struct Decision: Identifiable {
        let id = UUID()
        let command: DelegationCommand
        let value: Delegation

        var isReleaseReview: Bool {
            (command == .authorize && value.permission == "release")
                || (command == .approve && value.nextStep?.changesRepository == true)
        }

        var title: String {
            if command == .authorize, isReleaseReview { return "Authorize this release plan" }
            if command == .approve, let kind = value.nextStep?.kind, let operation = ReleaseOperation(rawValue: kind) {
                return operation.title
            }
            if command == .stop && value.item.status == "proposed" { return "Discard proposal" }
            if command == .stop && value.item.status == "completed" { return "Stop follow-up checks" }
            if command == .approve {
                switch value.nextStep?.kind {
                case "remind": return "Schedule reminder"
                case "draft-pr": return "Open draft pull request"
                case "workflow": return "Approve workflow"
                default: break
                }
            }
            return command.label
        }

        var explanation: String {
            switch command {
            case .start: return "Start the steps shown for this assignment. Each change still requires separate approval."
            case .authorize:
                if isReleaseReview {
                    return "Allow each listed change once, as its checks pass, until " + InsightClock.display(value.expiresAt)
                        + ". Pause or freeze to revoke future changes. Dispatched actions may finish."
                }
                if value.changeLimitReached {
                    return "The assignment can run checks. Its change limit will pause the plan before a reminder is scheduled."
                }
                return "After all checks pass, GAIA may schedule this one reminder in a dedicated conversation without asking again. Permission expires " +
                    InsightClock.display(value.expiresAt) + ". Pause or freeze to revoke. Scheduling doesn’t confirm delivery."
            case .pause: return "Pause future steps. Work already dispatched may finish."
            case .resume: return "Continue checking this assignment using the permissions shown."
            case .check: return "Ask GAIA to check the current evidence."
            case .reject: return "Decline this change and stop the remaining steps."
            case .stop:
                if value.item.status == "completed" { return "Keep the recorded result and end future checks. Existing scheduled tasks won’t change." }
                return value.item.status == "proposed" ? "Discard this proposal without starting it."
                    : "Stop future steps. Work already dispatched may still take effect."
            case .audit:
                return "Recheck the evidence daily until " + InsightClock.display(value.expiresAt) + ". GAIA won’t repeat any changes."
            case .acknowledge:
                return "Confirm you received the reminder. This won’t send another one."
            case .wrongResult, .alreadyResolved, .badTiming, .wrongContext:
                return "Record this feedback without approving changes."
            case .approve:
                if let kind = value.nextStep?.kind, let operation = ReleaseOperation(rawValue: kind) {
                    return operation.risk
                }
                switch value.nextStep?.kind {
                case "remind":
                    return "Approve one reminder in a dedicated conversation. Scheduling doesn’t confirm delivery."
                case "draft-pr":
                    return "Open one draft pull request on GitHub. People with repository access can see it."
                default:
                    return "Run this specific workflow version with empty input. It may change external data."
                }
            case .confirm: return "Record that you completed this step. GAIA may continue to the next step."
            }
        }
    }

    let id: String
    private let api: ActivityClient
    private let authority = OAuthCredentialState.shared.currentAuthority
    private let profile = ServerProfile.current
    private var generation = UUID()
    private(set) var stale = true
    @Published private(set) var loading = false
    @Published private(set) var saving = false
    @Published private(set) var issue: String?
    @Published private(set) var notice: String?
    @Published private(set) var assignment: Delegation?
    @Published private(set) var access: DelegationCapabilities?
    @Published var pending: Decision?

    init(_ id: String, api: ActivityClient) {
        self.id = id
        self.api = api
    }

    var current: Bool { authority == OAuthCredentialState.shared.currentAuthority && profile == ServerProfile.current }
    var canAct: Bool { current && !stale && !loading && !saving && assignment != nil }

    func clear() {
        generation = UUID()
        assignment = nil
        pending = nil
        access = nil
        stale = true
        loading = false
        notice = nil
        issue = nil
    }

    func load() async {
        guard current, !saving, !Task.isCancelled else { return }
        let token = UUID()
        generation = token
        stale = true
        loading = true
        defer { if token == generation { loading = false } }
        do {
            let access = try await api.capabilities()
            guard current, !Task.isCancelled, generation == token else { return }
            guard access.enabled else { throw NetworkError.httpError(statusCode: 403, message: "") }
            let value = try await api.detail(id)
            guard current, !Task.isCancelled, generation == token else { return }
            if let previous = assignment, previous.item.revision != value.item.revision {
                pending = nil
                notice = previous.item.status == "running" ? nil : "The plan changed. Review the new details before deciding."
            }
            assignment = value
            self.access = access
            stale = false
            issue = nil
        } catch {
            guard current, !Task.isCancelled, generation == token else { return }
            pending = nil
            if ActivityProblem.denied(error) { clear() }
            issue = ActivityProblem.message(error)
        }
    }

    /// A write may still be settling after authorization. Read its result without issuing another command.
    func followRepositoryChange() async {
        for delay in [2, 3, 5, 8] {
            guard canAct, pending == nil, assignment?.item.status == "running",
                  assignment?.steps.contains(where: \.changesRepository) == true else { return }
            let token = generation
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled, canAct, pending == nil, token == generation else { return }
            await load()
        }
    }

    func available(_ command: DelegationCommand) -> Bool {
        guard canAct, let assignment, assignment.commands.contains(command) else { return false }
        if (command == .authorize || command == .approve),
           ReleasePlan(assignment.steps.map(\.label)).problem != nil { return false }
        if command == .authorize {
            if assignment.permission == "release" { return access?.permitsRelease(assignment) == true }
            return access?.permissions.contains(.selected) == true
        }
        if assignment.permission == "release", command == .approve || command == .resume {
            guard access?.releases == true else { return false }
        }
        return command != .approve || access?.permitsApproval(assignment.nextStep?.kind ?? "") == true
    }

    func prepare(_ command: DelegationCommand) {
        guard available(command), let assignment else { return }
        pending = Decision(command: command, value: assignment)
    }

    /// A lost approval response must never cause a second dispatch. Refresh first.
    func decide(_ decision: Decision) async {
        guard available(decision.command), decision.value.id == id, let assignment,
              decision.value.item.revision == assignment.item.revision else { return }
        let token = generation
        pending = nil
        issue = nil
        notice = nil
        saving = true
        stale = true
        defer { saving = false }
        do {
            let response = try await api.decide(decision.command, on: assignment, requestID: decision.id)
            guard current, generation == token, response.id == id else { return }
            self.assignment = response
            if decision.command.isFeedback { notice = "Feedback recorded." }
            stale = false
        } catch {
            guard current, generation == token else { return }
            if ActivityProblem.denied(error) { clear() }
            issue = ActivityProblem.message(error, writing: true)
        }
    }
}

extension Delegation {
    var nextStep: Step? { steps.first { !["confirmed", "verified"].contains($0.status) } }
}
