import GaiaSDK
import SwiftUI

@MainActor
final class AdaptiveIdentityViewModel: ObservableObject {
    enum Destination: Hashable {
        case all
        case personal
        case project(String)

        var projectId: String? {
            if case let .project(id) = self { return id }
            return nil
        }

        var journalFilter: String? {
            self == .personal ? "personal" : projectId
        }
    }

    let owner: AdaptiveIdentityOwner
    let client: AdaptiveIdentityClient
    private let projectClient: ProjectsClient
    enum Tab: String, CaseIterable { case overview = "Overview", journal = "Journal", changes = "Changes" }
    private var selectedTab = Tab.overview
    private var generation = UUID()
    private var projectsGeneration = UUID()
    @Published private(set) var projectsError: String?
    @Published private(set) var reflecting = false
    private var nextCursor: String?
    private var changesCursor: String?
    @Published private(set) var changes: [IdentityJournalEntry] = []
    @Published private(set) var hasMoreChanges = false

    @Published private(set) var settings: AdaptiveIdentitySettings?
    @Published private(set) var entries: [IdentityJournalEntry] = []
    @Published private(set) var profile: [IdentityJournalEntry] = []
    @Published private(set) var lastReflection: IdentityJournalEntry?
    @Published private(set) var projects: [GaiaProject] = []
    @Published private(set) var hasMore = false
    @Published private(set) var busy = false
    @Published private(set) var loading = false
    @Published var query = ""
    @Published var kind: IdentityJournalKind?
    @Published var statusFilter: IdentityJournalStatus?
    @Published var author: IdentityJournalAuthor?
    @Published var dateFilter = false
    @Published var firstDay = Date()
    @Published var lastDay = Date()

    var hasJournalFilters: Bool {
        kind != nil || statusFilter != nil || author != nil || dateFilter
    }

    func clearJournalFilters() {
        kind = nil
        statusFilter = nil
        author = nil
        dateFilter = false
    }

    private var dateRange: (from: Date?, to: Date?) {
        guard dateFilter else { return (nil, nil) }
        let calendar = Calendar.current
        return (calendar.startOfDay(for: firstDay),
                calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: max(firstDay, lastDay))))
    }
    @Published var destination = Destination.all {
        didSet {
            if oldValue != destination { receipt = nil }
        }
    }
    @Published var error: String?
    @Published var receipt: String?

    init(owner: AdaptiveIdentityOwner, client: AdaptiveIdentityClient, projects: ProjectsClient) {
        self.owner = owner
        self.client = client
        self.projectClient = projects
    }

    func loadProjects() async {
        let request = UUID()
        projectsGeneration = request
        do {
            let result = try await projectClient.list()
            guard request == projectsGeneration, !Task.isCancelled else { return }
            projects = result
            projectsError = nil
            if let id = destination.projectId, !result.contains(where: { $0.id == id }) {
                destination = .all
                projectsError = "This project is no longer available. The destination has been reset."
            }
        } catch {
            if request == projectsGeneration && !Task.isCancelled {
                projectsError = "Couldn’t load projects. Pull down to try again."
            }
        }
    }

    func refresh(tab: Tab? = nil, searchOnly: Bool = false) async {
        if let tab { selectedTab = tab }
        let display = selectedTab
        let request = UUID()
        generation = request
        entries = []
        profile = []
        lastReflection = nil
        hasMore = false
        hasMoreChanges = false
        changesCursor = nil
        changes = []
        nextCursor = nil
        error = nil
        loading = true
        defer { if generation == request { loading = false } }
        do {
            if !searchOnly || settings == nil {
                let state = try await client.settings(for: owner)
                guard generation == request, !Task.isCancelled else { return }
                settings = state
            }
            switch display {
            case .overview:
                async let tendencies = client.profile(for: owner, projectId: destination.projectId)
                async let latest = client.journal(for: owner, kind: .reflection,
                                                  projectId: destination.journalFilter ?? "personal", limit: 1)
                let result = try await (tendencies, latest)
                guard generation == request, !Task.isCancelled else { return }
                profile = result.0
                lastReflection = result.1.entries.first
            case .journal:
                let result = try await client.journal(for: owner, query: query, kind: kind, projectId: destination.journalFilter,
                                                      author: author, from: dateRange.from, to: dateRange.to, status: statusFilter)
                guard generation == request, !Task.isCancelled else { return }
                entries = result.entries
                nextCursor = result.nextCursor
                hasMore = nextCursor != nil
            case .changes:
                await loadChanges()
            }
        } catch {
            if generation == request && !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    func loadMore() async {
        guard !busy, !loading, let cursor = nextCursor else { return }
        let request = generation
        busy = true
        defer { busy = false }
        do {
            let page = try await client.journal(for: owner, query: query, kind: kind,
                                                projectId: destination.journalFilter, cursor: cursor, author: author,
                                                from: dateRange.from, to: dateRange.to, status: statusFilter)
            guard generation == request, !Task.isCancelled else { return }
            let known = Set(entries.map(\.id))
            entries += page.entries.filter { !known.contains($0.id) }
            nextCursor = page.nextCursor
            hasMore = nextCursor != nil
        } catch {
            if generation == request && !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    func loadChanges(more: Bool = false) async {
        guard !more || (changesCursor != nil && !busy) else { return }
        let request = generation
        let cursor = more ? changesCursor : nil
        busy = true
        defer { busy = false }
        do {
            let page = try await client.changes(for: owner, projectId: destination.projectId, cursor: cursor)
            guard generation == request, !Task.isCancelled else { return }
            changes = (more ? changes : []) + page.entries
            changesCursor = page.nextCursor
            hasMoreChanges = changesCursor != nil
        } catch { if generation == request && !Task.isCancelled { self.error = error.localizedDescription } }
    }

    func setMode(_ mode: AdaptiveIdentityMode) async {
        guard let settings, settings.mode != mode, settings.allows(mode), !loading else { return }
        await mutate {
            self.settings = try await self.client.setMode(mode, for: self.owner, revision: settings.revision)
        }
    }

    func reflect() async {
        guard !busy, !loading, settings?.mode == .learn, settings?.learningAvailable == true else { return }
        let target = destination
        let scope = projectName(target.projectId)
        reflecting = true
        defer { reflecting = false }
        await mutate {
            let queued = try await self.client.reflect(for: self.owner, projectId: target.projectId)
            guard target == self.destination else { return }
            switch queued {
            case 0: self.receipt = "No pending experiences in \(scope)."
            case 1: self.receipt = "Queued 1 experience in \(scope) for reflection."
            default: self.receipt = "Queued \(queued) experiences in \(scope) for reflection."
            }
        }
    }

    func reset() async {
        await mutate { try await self.client.resetJournal(for: self.owner) }
    }

    private func mutate(_ action: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        receipt = nil
        defer { busy = false }
        do {
            try await action()
            await refresh()
        } catch {
            let message = error.localizedDescription
            await refresh()
            self.error = message
        }
    }

    var destinationChoices: [GaiaProject] {
        guard let id = destination.projectId, let selected = projects.first(where: { $0.id == id }) else {
            return projects
        }
        return [selected] + projects.filter { $0.id != id }
    }

    func projectName(_ id: String?) -> String {
        guard let id else { return "Personal" }
        return projects.first { $0.id == id }?.name ?? "Project"
    }
}
