import GaiaSDK
import Foundation

@MainActor
final class InsightPreferencesModel: ObservableObject {
    @Published private(set) var status: InsightsStatus?
    private(set) var clock: InsightClock?
    @Published private(set) var diagnostics: InsightDiagnostics?
    @Published private(set) var loadingDiagnostics = false
    @Published private(set) var original: InsightPreferences?
    @Published private(set) var sources: [InsightSource] = []
    @Published private(set) var sourcesUnavailable = false
    @Published private(set) var loadingSources = false
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var notice: String?
    @Published var draft: InsightPreferences?
    let api: InsightsClient
    private let authority = OAuthCredentialState.shared.currentAuthority
    private let profile = ServerProfile.current
    private var generation = UUID()
    private var diagnosticsGeneration = UUID()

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
        loadingDiagnostics = false
        busy = false
        sources = []
        sourcesUnavailable = false
        loadingSources = false
        error = nil
        notice = nil
    }

    func load() async {
        guard !busy, isCurrent else { return }
        let token = generation
        await loadSettings()
        if accepts(token), original != nil { await refreshDiagnostics() }
    }

    // Diagnostics are optional. They must not keep the whole form disabled.
    private func loadSettings() async {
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
            let catalog = try? await api.sources()
            guard accepts(token) else { return }
            // Activation retries when draft is nil. Never publish a half-loaded draft on cancellation.
            original = settings
            draft = settings
            sources = visibleSources(catalog ?? [], settings: settings)
            sourcesUnavailable = catalog == nil
            error = nil
        } catch {
            guard accepts(token) else { return }
            self.error = (error as? NetworkError)?.insightStatusCode == 404
                ? "This server doesn’t support Insights yet."
                : "Couldn’t load all settings. Try again."
        }
    }

    private func visibleSources(_ catalog: [InsightSource], settings: InsightPreferences) -> [InsightSource] {
        var seen = Set<String>()
        return catalog.filter { (status?.available == true || settings.sources.contains($0.id)) && seen.insert($0.id).inserted }
    }

    /// A failed catalog request says nothing about the validity of existing grants.
    /// Retry just the catalog, keeping unsaved changes in the form.
    func retrySources() async {
        guard isCurrent, sourcesUnavailable, !busy, !loadingSources, let original else { return }
        let token = generation
        loadingSources = true
        defer { if token == generation { loadingSources = false } }
        guard let catalog = try? await api.sources(), accepts(token), self.original == original else { return }
        sources = visibleSources(catalog, settings: original)
        sourcesUnavailable = false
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
                loadingSources = true
                let updated = try? await api.sources()
                guard accepts(token) else { return }
                loadingSources = false
                sourcesUnavailable = updated == nil
                sources = visibleSources(updated ?? [], settings: saved)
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
        await loadSettings()
        guard accepts(token) else { return }
        if let changedDraft {
            if original == previous, error == nil, status?.available == true {
                draft = changedDraft
            } else {
                notice = "Your access or settings changed. Review the current choices before saving."
            }
        }
        if original != nil { await refreshDiagnostics() }
    }

    func refreshDiagnostics() async {
        guard isCurrent, status?.available == true, let revision = original?.revision else { return }
        let token = generation
        let request = UUID()
        diagnosticsGeneration = request
        loadingDiagnostics = true
        defer { if token == generation && request == diagnosticsGeneration { loadingDiagnostics = false } }
        let report = try? await api.diagnostics()
        guard accepts(token), request == diagnosticsGeneration, revision == original?.revision else { return }
        diagnostics = report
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
