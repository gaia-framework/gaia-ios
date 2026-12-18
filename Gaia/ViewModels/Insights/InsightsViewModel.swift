import Foundation
import GaiaSDK

struct InsightClock {
    private let offset: TimeInterval

    init(serverTime: String) throws {
        guard let server = Self.date(serverTime) else { throw NetworkError.invalidResponse }
        offset = server.timeIntervalSinceNow
    }

    var now: Date { Date().addingTimeInterval(offset) }

    func isCurrent(_ expiresAt: String) -> Bool {
        guard let expiry = Self.date(expiresAt) else { return false }
        return expiry > now
    }

    static func date(_ value: String) -> Date? {
        (try? Date(value, strategy: .iso8601)) ??
            (try? Date(value, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }

    static func display(_ value: String) -> String {
        date(value)?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown"
    }
}

extension Insight {
    var kindLabel: String { kind.replacingOccurrences(of: "_", with: " ").capitalized }
    var confidence: String {
        switch classification {
        case "verified": "Verified"
        case "supported": "Supported"
        default: "Suggestion"
        }
    }
}

extension NetworkError {
    var insightStatusCode: Int? {
        switch self {
        case .httpError(let status, _), .apiError(let status, _, _): status
        default: nil
        }
    }
}

extension InsightPreferences {
    func grantsAccess(to scope: InsightScope) -> Bool {
        if let id = scope.projectId, !sources.contains("project:" + id) { return false }
        if let id = scope.assistantId, !sources.contains("assistant:" + id) { return false }
        return true
    }

    func allowsGoals(in scope: InsightScope) -> Bool {
        // Manually entered Personal goals do not require access to any feed.
        enabled && !paused && shadow != true && grantsAccess(to: scope)
    }
}

@MainActor
final class InsightsViewModel: ObservableObject {
    struct Query: Equatable {
        var scope: InsightScope
        var tab: InsightsClient.List = .inbox
    }

    struct Destination: Identifiable {
        let id: String
        let name: String
    }

    @Published var query: Query {
        didSet {
            guard query != oldValue else { return }
            // The owner's destinations are independent of the tab or selected scope.
            if isCurrent { resetResults() } else { invalidate() }
        }
    }

    @Published private(set) var projects: [Destination] = []
    @Published private(set) var assistants: [Destination] = []
    @Published private(set) var items: [Insight] = []
    @Published private(set) var next: String?
    @Published private(set) var status: InsightsStatus?
    @Published private(set) var preferences: InsightPreferences?
    @Published private(set) var loading = false
    @Published private(set) var refreshing = false
    @Published private(set) var error: String?
    @Published private(set) var notice: String?
    @Published private(set) var catalogUnavailable = false
    @Published private(set) var reviewingHistory = false
    @Published var historyPreview: InsightHistoryPreview?
    private(set) var historyClock: InsightClock?
    private let authority = OAuthCredentialState.shared.currentAuthority
    private let profile = ServerProfile.current
    private let api: InsightsClient
    private var generation = UUID()
    private var catalogGeneration = UUID()
    private var refreshGeneration = UUID()

    convenience init(services: ServiceBundle, scope: InsightScope, briefing: Bool = false) {
        self.init(api: services.insights, scope: scope, briefing: briefing)
    }

    init(api: InsightsClient, scope: InsightScope, briefing: Bool = false) {
        self.api = api
        query = Query(scope: scope, tab: briefing ? .briefing : .inbox)
    }

    var isCurrent: Bool { authority == OAuthCredentialState.shared.currentAuthority && profile == ServerProfile.current }
    var destinationName: String {
        let project = query.scope.projectId.map { id in projects.first { $0.id == id }?.name ?? "Selected project" }
        let assistant = query.scope.assistantId.map { id in assistants.first { $0.id == id }?.name ?? "Selected assistant" }
        return "\(project ?? "Personal") · \(assistant ?? "GAIA")"
    }

    var mayOpenDetail: Bool {
        isCurrent && scopeGranted && status?.available == true && status?.shadow == false && preferences?.enabled == true &&
            preferences?.paused == false && preferences?.shadow != true && preferences?.sources.isEmpty == false
    }

    var mayOpenGoals: Bool {
        isCurrent && status?.available == true && status?.shadow == false && status?.continuityEnabled == true &&
            preferences?.allowsGoals(in: query.scope) == true
    }

    var scopeGranted: Bool {
        preferences?.grantsAccess(to: query.scope) == true
    }

    var canRefresh: Bool {
        mayOpenDetail && status?.running == true && historyClock != nil && !loading && !reviewingHistory && !refreshing
    }

    var canReviewHistory: Bool {
        guard mayOpenDetail, let preferences, historyClock != nil, !loading, !reviewingHistory, !refreshing,
              preferences.categories.contains("commitment") else { return false }
        return preferences.sources.contains("memory") || preferences.sources.contains("learned")
    }

    func previewHistory() async {
        guard isCurrent, canReviewHistory, let preferences else { return }
        let token = generation
        reviewingHistory = true
        notice = nil
        defer { if generation == token { reviewingHistory = false } }
        do {
            let preview = try await api.previewHistory(revision: preferences.revision, scope: query.scope)
            guard accepts(token) else { return }
            guard historyClock?.isCurrent(preview.expiresAt) == true else { throw NetworkError.invalidResponse }
            if preview.items.isEmpty {
                notice = "No eligible open commitments were found in the past 30 days."
            } else {
                historyPreview = preview
            }
        } catch {
            if accepts(token) {
                notice = (error as? NetworkError)?.insightStatusCode == 404
                    ? "This server doesn’t support reviewing past commitments."
                    : "Couldn’t verify past commitments. Refresh before trying again."
            }
        }
    }

    func importHistory(_ preview: InsightHistoryPreview, selected: Set<String>) async {
        guard isCurrent, canReviewHistory, historyPreview?.id == preview.id, !selected.isEmpty,
              preview.scope == query.scope, preferences?.revision == preview.revision,
              historyClock?.isCurrent(preview.expiresAt) == true else { return }
        let token = generation
        reviewingHistory = true
        historyPreview = nil
        defer { if generation == token { reviewingHistory = false } }
        do {
            let count = try await api.importHistory(preview, selected: selected)
            guard accepts(token) else { return }
            notice = "Added to this inbox: \(count)."
            reviewingHistory = false
            await load()
        } catch {
            if accepts(token) { notice = "Import couldn’t be confirmed. Refresh the inbox before trying again." }
        }
    }

    func invalidate() {
        resetResults()
        resetCatalog()
        preferences = nil
        status = nil
    }

    private func resetCatalog() {
        catalogGeneration = UUID()
        projects = []
        assistants = []
        catalogUnavailable = false
    }

    private func resetResults() {
        generation = UUID()
        refreshGeneration = UUID()
        historyPreview = nil
        historyClock = nil
        reviewingHistory = false
        items.removeAll()
        next = nil
        notice = nil
        error = nil
        loading = false
        refreshing = false
    }

    func clear() {
        invalidate()
    }

    func loadScopes() async {
        guard !Task.isCancelled else { return }
        guard isCurrent, let settings = preferences, settings.enabled, !settings.paused, settings.shadow != true,
              settings.sources.contains(where: { $0.hasPrefix("project:") || $0.hasPrefix("assistant:") }) else {
            resetCatalog()
            return
        }
        // A pull-to-refresh and a policy update can both request the same catalog.
        let token = UUID()
        catalogGeneration = token
        let catalog = try? await api.destinations(for: settings)
        guard isCurrent, !Task.isCancelled, catalogGeneration == token, settings == preferences else { return }
        var seen = Set<String>()
        var newProjects = [Destination]()
        var newAssistants = [Destination]()
        for source in catalog ?? [] where seen.insert(source.id).inserted {
            let entry = Destination(id: String(source.id.dropFirst(source.kind.count + 1)), name: source.label)
            if source.kind == "project" { newProjects.append(entry) }
            else { newAssistants.append(entry) }
        }
        projects = newProjects
        assistants = newAssistants
        catalogUnavailable = catalog == nil
    }

    func load(more: Bool = false) async {
        guard isCurrent else { clear(); return }
        guard !Task.isCancelled, !reviewingHistory, !more || (!loading && next != nil) else { return }
        let token = UUID()
        generation = token
        loading = true
        defer { if generation == token { loading = false } }
        do {
            let health = try await api.status()
            guard accepts(token) else { return }
            let clock = try InsightClock(serverTime: health.serverTime)
            guard health.available, !health.shadow else {
                invalidate()
                status = health
                return
            }
            let prefs = try await api.preferences()
            guard accepts(token) else { return }
            if prefs != preferences {
                resetCatalog()
                historyPreview = nil
                items.removeAll()
                next = nil
            }
            status = health
            historyClock = clock
            preferences = prefs
            guard mayOpenDetail else {
                items.removeAll()
                next = nil
                error = nil
                return
            }
            let cursor = more ? next : nil
            let page = try await api.list(query.tab, scope: query.scope, after: cursor)
            guard accepts(token) else { return }
            var seen = Set<String>()
            let entries = (cursor == nil ? [] : items) + page.items
            items = entries.filter {
                query.scope.contains($0) && seen.insert($0.id).inserted &&
                    (query.tab == .history || ($0.state == "active" && clock.isCurrent($0.expiresAt)))
            }
            next = page.nextCursor == cursor ? nil : page.nextCursor
            error = nil
        } catch {
            guard accepts(token) else { return }
            invalidate()
            self.error = (error as? NetworkError)?.insightStatusCode == 404
                ? "This server doesn’t support Insights yet."
                : "Couldn’t verify the inbox. Connect to GAIA and try again."
        }
    }

    func refresh() async {
        guard canRefresh, isCurrent else { return }
        let token = UUID()
        refreshGeneration = token
        refreshing = true
        defer { if refreshGeneration == token { refreshing = false } }
        do {
            let count = try await api.refresh(scope: query.scope)
            guard refreshGeneration == token, isCurrent, !Task.isCancelled else { return }
            notice = count == 0 ? "No new checks were queued." : "Checking your selected sources in the background."
            await load()
        } catch {
            guard refreshGeneration == token, isCurrent, !Task.isCancelled else { return }
            notice = "Couldn’t request a new check. Try again later."
        }
    }

    private func accepts(_ token: UUID) -> Bool {
        isCurrent && generation == token && !Task.isCancelled
    }
}
