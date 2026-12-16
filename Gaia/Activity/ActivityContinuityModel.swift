import GaiaSDK
import SwiftUI

/// Keep the server checkpoint and every draft pinned to one signed-in destination.
@MainActor
final class ActivityContinuityModel: ObservableObject {
    @Published var page: ActivityPlanningPage?
    @Published private(set) var state: ActivityContinuity?
    @Published private(set) var scope: InsightScope
    @Published private(set) var issue: String?
    @Published private(set) var busy = false
    @Published private(set) var stale = true
    private let api: ActivityClient
    private let authority = OAuthCredentialState.shared.currentAuthority
    private var generation = UUID()
    private var saving = false
    private var pendingLoad: InsightScope?

    init(api: ActivityClient, scope: InsightScope = .personal) {
        self.api = api
        self.scope = scope
    }

    var current: Bool { authority == OAuthCredentialState.shared.currentAuthority }
    var canEdit: Bool { current && !busy && !stale && state != nil }

    func clear() {
        generation = UUID()
        pendingLoad = nil
        state = nil
        page = nil
        stale = true
        issue = nil
        busy = false
    }

    func load(_ destination: InsightScope? = nil) async {
        guard current else { clear(); return }
        guard !saving else {
            // A foreground transition or a destination change can race the previous write.
            if state == nil || (destination != nil && destination != scope) { pendingLoad = destination ?? scope }
            return
        }
        if let destination, scope != destination {
            clear()
            scope = destination
        }
        let token = UUID()
        generation = token
        stale = true
        busy = true
        defer { if token == generation { busy = false } }
        do {
            let result = try await api.continuity(in: scope)
            guard current, token == generation, !Task.isCancelled else { return }
            state = result
            issue = nil
            stale = false
        } catch {
            guard current, token == generation, !Task.isCancelled else { return }
            if ActivityProblem.denied(error) { state = nil; page = nil }
            // A deployment predating the briefing has no controls to show.
            let missing = (error as? NetworkError)?.insightStatusCode == 404
            issue = missing && scope == .personal ? nil : ActivityProblem.message(error)
        }
    }

    /// Resolve a suggestion to fresh, completed work before asking to save its steps.
    func completedAssignment(_ id: String) async -> Delegation? {
        guard canEdit else { return nil }
        let token = generation
        busy = true
        defer { if token == generation { busy = false } }
        let value = try? await api.detail(id)
        guard current, token == generation, !Task.isCancelled else { return nil }
        guard let value, value.item.scope == scope, value.canSaveRoutine else {
            issue = "This assignment is no longer available as a routine. Refresh to check the latest work."
            return nil
        }
        issue = nil
        return value
    }

    @discardableResult
    func save(_ action: ActivityContinuityAction, on reviewed: ActivityContinuity) async -> ActivityBriefing? {
        guard canEdit else { return nil }
        guard reviewed.scope == scope, state?.briefing.revision == reviewed.briefing.revision else {
            issue = "This destination changed. Review the current version before deciding."
            return nil
        }
        let token = generation
        busy = true
        saving = true
        issue = nil
        defer {
            saving = false
            if generation == token { busy = false }
            if let pendingLoad {
                self.pendingLoad = nil
                let pendingGeneration = generation
                Task { @MainActor in
                    if generation == pendingGeneration { await load(pendingLoad) }
                }
            }
        }
        do {
            let result = try await api.updateContinuity(action, on: reviewed)
            guard current, token == generation else { return nil }
            state = result
            return result.briefing
        } catch {
            guard current, token == generation else { return nil }
            if ActivityProblem.denied(error) { state = nil; page = nil }
            let status = (error as? NetworkError)?.insightStatusCode
            if status == 409 {
                saving = false
                await load()
                if current && !stale {
                    if case NetworkError.apiError(_, let detail?, _) = error {
                        issue = detail
                    } else {
                        issue = "This work changed. Review the latest version before trying again."
                    }
                }
            } else {
                stale = status != 400 && status != 422
                issue = ActivityProblem.message(error, writing: true)
            }
            return nil
        }
    }
}

extension InsightScope {
    func activityName(_ sources: [InsightSource]) -> String {
        var labels = [String]()
        if let projectId {
            labels.append(sources.first { $0.id == "project:" + projectId }?.label ?? "Project " + String(projectId.prefix(8)))
        }
        if let assistantId {
            labels.append(sources.first { $0.id == "assistant:" + assistantId }?.label ?? "Assistant " + String(assistantId.prefix(8)))
        }
        return labels.isEmpty ? "Personal" : labels.joined(separator: " · ")
    }
}
