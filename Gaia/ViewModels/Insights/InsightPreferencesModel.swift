import GaiaSDK
import Foundation

@MainActor
final class InsightPreferencesModel: ObservableObject {
    @Published private(set) var status: InsightsStatus?
    private(set) var clock: InsightClock?
    @Published private(set) var diagnostics: InsightDiagnostics?
    @Published private(set) var original: InsightPreferences?
    @Published private(set) var sources: [InsightSource] = []
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var notice: String?
    @Published var draft: InsightPreferences?
    let api: InsightsClient
    private let authority = OAuthCredentialState.shared.currentAuthority
    private let profile = ServerProfile.current
    private var generation = UUID()

    init(api: InsightsClient) {
        self.api = api
    }

    var isCurrent: Bool { authority == OAuthCredentialState.shared.currentAuthority && profile == ServerProfile.current }
    var changed: Bool { draft != original }

    func clear() {
        generation = UUID()
        original = nil
        draft = nil
        status = nil
        clock = nil
        diagnostics = nil
        busy = false
        sources = []
        error = nil
        notice = nil
    }

    func load() async {
        guard !busy, isCurrent else { return }
        let token = generation
        busy = true
        defer { if token == generation { busy = false } }
        do {
            let health = try await api.status()
            guard accepts(token) else { return }
            status = health
            clock = try? InsightClock(serverTime: health.serverTime)
            let settings = try await api.preferences()
            guard accepts(token) else { return }
            original = settings
            draft = settings
            error = nil
            if health.available { await refreshDiagnostics() }
            guard accepts(token) else { return }
            let catalog = try await api.sources()
            guard accepts(token) else { return }
            sources = health.available ? catalog : catalog.filter { settings.sources.contains($0.id) }
        } catch {
            guard accepts(token) else { return }
            self.error = (error as? NetworkError)?.insightStatusCode == 404
                ? "This server doesn’t support Insights yet."
                : "Couldn’t load all settings. Try again."
        }
    }

    func prepareDisable() {
        guard isCurrent, var next = original else { return }
        next.enabled = false
        next.paused = false
        next.sources = []
        next.toast = false
        next.push = false
        next.voice = false
        next.briefingTime = nil
        next.investigate = false
        next.personalize = false
        next.model = false
        if next.reliability != nil { next.reliability = .init() }
        if next.clarifyDates != nil { next.clarifyDates = false }
        if next.shadow != nil { next.shadow = false }
        if next.respectAvailability != nil { next.respectAvailability = false }
        if next.reflectOnFeedback != nil { next.reflectOnFeedback = false }
        next.focusUntil = nil
        if next.semantic != nil { next.semantic = false }
        draft = next
    }

    func save(session: AppSessionStore) async {
        guard var draft, let original, !busy, changed, isCurrent else { return }
        draft.reconcileReliability()
        guard draft.reliability?.validPriorities != false else {
            error = "Use up to 10 different priorities, each 140 characters or fewer."
            return
        }
        if draft.reliability?.autoReminders == true, original.reliability?.autoReminders != true,
           draft.paused || draft.shadow == true || status?.serverShadow == true || status?.supportsAutomaticReminders != true {
            error = "Resume checks and leave Preview only before enabling automatic reminders. Your server must allow actions and scheduled tasks."
            return
        }
        if draft.reflectOnFeedback == true && (!draft.personalize || !draft.sources.contains("identity")) {
            draft.reflectOnFeedback = false
        }
        let token = generation
        busy = true
        error = nil
        notice = nil
        defer { if generation == token { busy = false } }
        do {
            if draft.enabled && draft.push && !original.push {
                let allowed = await PushNotificationManager.shared.ensureAuthorizedForRemoteNotifications()
                guard accepts(token) else { return }
                guard allowed else {
                    error = "Push needs notification permission. Turn off push here or allow notifications in Settings."
                    return
                }
            }
            let saved = try await api.save(draft, comparedTo: original)
            guard accepts(token) else { return }
            self.original = saved
            self.draft = saved
            notice = "Settings saved."
            NotificationCenter.default.post(name: .gaiaInsightPolicyChanged, object: nil)
            session.invalidateInsights()
            if original.shadow != saved.shadow, let updated = try? await api.status() {
                guard accepts(token) else { return }
                status = updated
                clock = try? InsightClock(serverTime: updated.serverTime)
            }
            // Enabling or resuming makes connected sources discoverable. Never retain a revoked grant's name.
            if original.enabled != saved.enabled || original.paused != saved.paused || original.sources != saved.sources {
                sources = []
                let updated = try? await api.sources()
                guard accepts(token) else { return }
                if let updated {
                    sources = status?.available == true ? updated : updated.filter { saved.sources.contains($0.id) }
                } else {
                    error = "Your choices were saved. Reload to check available sources."
                }
            }
            await refreshDiagnostics()
            guard accepts(token) else { return }
            if saved.push != original.push || saved.toast != original.toast { await session.refreshNotificationPreferences() }
        } catch {
            guard accepts(token) else { return }
            self.error = (error as? NetworkError)?.insightStatusCode == 409
                ? "Settings changed on another device. Reload before editing again."
                : "The update couldn’t be confirmed. Reload to check your settings."
        }
    }

    func revalidate() async {
        guard isCurrent, !busy else { return }
        let changedDraft = changed ? draft : nil
        let previous = original
        clear()
        let token = generation
        await load()
        guard accepts(token), let changedDraft else { return }
        if original == previous, error == nil, status?.available == true {
            draft = changedDraft
        } else {
            notice = "Your access or settings changed. Review the current choices before saving."
        }
    }

    func refreshDiagnostics() async {
        guard isCurrent, status?.available == true else { return }
        let token = generation
        let report = try? await api.diagnostics()
        if accepts(token) { diagnostics = report }
    }

    func clearHistory(session: AppSessionStore) async {
        guard !busy, isCurrent else { return }
        let token = generation
        busy = true
        notice = nil
        defer { if generation == token { busy = false } }
        do {
            _ = try await api.clearHistory()
            guard accepts(token) else { return }
            error = nil
            notice = "Insight history cleared."
            NotificationCenter.default.post(name: .gaiaInsightPolicyChanged, object: nil)
            session.invalidateInsights()
        } catch {
            if accepts(token) { self.error = "Couldn’t confirm the deletion. Check your history before retrying." }
        }
    }

    private func accepts(_ token: UUID) -> Bool {
        generation == token && isCurrent && !Task.isCancelled
    }
}
