import Foundation
import GaiaSDK

extension InsightContinuity.Signal {
    var reasonLabel: String {
        switch reason {
        case "behavior_snoozed": "You snoozed this update"
        case "behavior_dismissed": "You dismissed this update"
        case "behavior_resolved_early": "You resolved this before an alert"
        case "behavior_investigated": "You asked GAIA to investigate"
        default: reason.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

@MainActor
final class InsightContinuityModel: ObservableObject {
    let scope: InsightScope
    @Published private(set) var page: InsightContinuity?
    @Published private(set) var preferences: InsightPreferences?
    @Published private(set) var serverAllowsVoice = false
    @Published private(set) var titles: [String: String] = [:]
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var notice: String?

    private let api: InsightsClient
    private let authority = OAuthCredentialState.shared.currentAuthority
    private let profile = ServerProfile.current
    private var generation = UUID()
    private var clock: InsightClock?

    init(api: InsightsClient, scope: InsightScope) {
        self.api = api
        self.scope = scope
    }

    var isCurrent: Bool {
        authority == OAuthCredentialState.shared.currentAuthority && profile == ServerProfile.current
    }

    static func spokenRequirement(serverAllowsVoice: Bool, ownerAllowsVoice: Bool) -> String? {
        guard serverAllowsVoice else { return "This server has paused voice offers. You can still turn off spoken briefings." }
        guard ownerAllowsVoice else { return "Turn on Offer updates during voice calls in Sources and delivery first." }
        return nil
    }

    var planningZone: TimeZone? {
        (page?.timeZone ?? preferences?.timeZone).flatMap(InsightTimeZone.resolve)
    }

    var linkedIDs: Set<String> {
        guard let page else { return [] }
        let grouped = page.smartCatchUp ? page.groups.flatMap(\.itemIds) : []
        let situations = Set(page.situations.map(\.id))
        let standalone = page.goals.filter { !situations.contains($0.id) }
        return Set(standalone.flatMap(\.matches) + grouped)
    }

    // Automatic checks can finish without a revision bump. Delegation pre-fills
    // the objective and unfinished steps, so both must still match the editor.
    func allowsDelegation(of goal: InsightGoal) -> Bool {
        guard isCurrent, let current = page?.goals.first(where: { $0.id == goal.id }),
              current.state == .active, current.title == goal.title else { return false }
        return current.steps.filter { !$0.done }.map(\.label) == goal.steps.filter { !$0.done }.map(\.label)
    }

    func clear() {
        generation = UUID()
        page = nil
        clock = nil
        preferences = nil
        serverAllowsVoice = false
        titles = [:]
        busy = false
        error = nil
        notice = nil
    }

    private func accepts(_ token: UUID) -> Bool {
        isCurrent && generation == token && !Task.isCancelled
    }

    func load() async {
        guard isCurrent else { clear(); return }
        let token = UUID()
        generation = token
        busy = true
        defer { if token == generation && busy { busy = false } }
        do {
            let health = try await api.status()
            guard accepts(token) else { return }
            guard health.continuityEnabled == true, health.available, !health.shadow else {
                unavailable()
                return
            }
            let clock = try? InsightClock(serverTime: health.serverTime)
            let prefs = try await api.preferences()
            guard accepts(token) else { return }
            guard prefs.allowsGoals(in: scope) else {
                unavailable()
                return
            }
            let fresh = try await api.continuity(scope: scope)
            guard accepts(token) else { return }
            serverAllowsVoice = health.allowsVoice
            self.clock = clock
            page = fresh
            preferences = prefs
            titles = [:]
            error = nil
            // The verified page is usable before optional link labels arrive.
            busy = false
            await loadTitles(token: token)
        } catch {
            guard accepts(token) else { return }
            if [403, 404].contains((error as? NetworkError)?.insightStatusCode ?? 0) {
                unavailable()
            } else {
                clear()
                self.error = "Couldn’t verify your goals and learning settings. Try again."
            }
        }
    }

    private func unavailable() {
        clear()
        error = "Goals and learning are unavailable for this inbox. Check access, pause and Preview only in Sources and delivery."
    }

    private func loadTitles(token: UUID) async {
        let linked = linkedIDs
        guard let clock, preferences?.sources.isEmpty == false, !linked.isEmpty else { titles = [:]; return }
        // Fetch a single page for human-readable labels. Each tap verifies the full detail afresh.
        let current: InsightPage
        do {
            current = try await api.list(scope: scope)
        } catch {
            guard accepts(token) else { return }
            if [401, 403, 404].contains((error as? NetworkError)?.insightStatusCode ?? 0) { unavailable() }
            return
        }
        guard accepts(token) else { return }
        titles = current.items.reduce(into: [:]) { result, item in
            if scope.contains(item), item.state == "active", linked.contains(item.id), clock.isCurrent(item.expiresAt) {
                result[item.id] = item.title
            }
        }
    }

    func submit(_ change: InsightContinuityChange, revision: Int) async {
        guard !busy, isCurrent, let page, page.scope == scope else { return }
        guard page.revision == revision else { await conflict(); return }
        let token = UUID()
        generation = token
        busy = true
        notice = nil
        defer { if generation == token && busy { busy = false } }
        do {
            let updated = try await api.updateContinuity(change, on: page)
            guard accepts(token) else { return }
            let zoneChanged = updated.timeZone.map { $0 != preferences?.timeZone } ?? false
            if zoneChanged || updated.workSchedule != page.workSchedule {
                // Recheck policy and refresh both revisions after an account-wide edit.
                NotificationCenter.default.post(name: .gaiaInsightPolicyChanged, object: nil)
                await load()
                return
            }
            self.page = updated
            titles = [:]
            error = nil
            busy = false
            await loadTitles(token: token)
        } catch {
            guard accepts(token) else { return }
            let status = (error as? NetworkError)?.insightStatusCode
            if status == 409 {
                await conflict()
            } else if status == 403 || status == 404 {
                unavailable()
            } else {
                clear()
                await load()
                if self.page != nil {
                    notice = status == 400 || status == 422
                        ? "That change wasn’t accepted. Check the requirements and try again."
                        : "Couldn’t confirm the change. Check the latest settings before trying again."
                }
            }
        }
    }

    private func conflict() async {
        clear()
        await load()
        if page != nil { notice = "Updated elsewhere. Review the latest version before making changes." }
    }
}
