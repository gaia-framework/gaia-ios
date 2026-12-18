import GaiaSDK
import Foundation

@MainActor
final class MemoryManagementViewModel: ObservableObject {
    static let pageSize = 50
    static let maxMemoryLength = 4096

    @Published private(set) var memories: [Memory] = []
    @Published private(set) var total = 0
    @Published private(set) var allTotal = 0
    @Published private(set) var nextCursor: String?
    @Published private(set) var hasLoadedSaved = false
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var isSummaryLoading = false
    @Published private(set) var busyMemoryId: String?
    @Published var searchText = ""
    @Published var pageErrorMessage: String?
    @Published var mutationErrorMessage: String?
    @Published var editErrorMessage: String?

    private let memoryService: MemoryService
    private var activeQuery = ""
    private var loadGeneration = 0
    private var summaryGeneration = 0
    // The overview and its destinations share this request even when navigation cancels a view task.
    private lazy var initialLoad = Task { await self.refresh() }

    var searchPending: Bool { trimmedSearchText != activeQuery }
    var hasMoreSaved: Bool { nextCursor?.isEmpty == false }
    var hasSavedResults: Bool { !memories.isEmpty || hasMoreSaved }

    var canClearSaved: Bool {
        !searchPending && activeQuery.isEmpty && allTotal > 1 && pageErrorMessage == nil &&
            !isLoading && !isLoadingMore && !isMutating
    }

    var organizeScope: String {
        projects.first { $0.id == organizeProject }?.name ?? "Personal"
    }

    var isMutating: Bool {
        busyMemoryId != nil
    }

    var trimmedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private let projectsClient: ProjectsClient?
    @Published private(set) var projects: [GaiaProject] = []
    @Published private(set) var organizeReceipt: String?
    @Published var organizeProject: String? {
        didSet { if oldValue != organizeProject { organizeReceipt = nil } }
    }
    @Published private(set) var freshDefault: Bool?
    @Published private(set) var learningPreference: MemoryLearningPreference?
    @Published private(set) var learned: [LearnedMemory] = []
    @Published private(set) var learningBusy = false
    @Published private(set) var organizing = false
    @Published private(set) var learnedCursor: String?
    @Published private(set) var learningError: String?
    @Published private(set) var hasLoadedLearning = false
    @Published private(set) var learnedError: String?
    @Published private(set) var loadingOlder = false

    init(memoryService: MemoryService, projects: ProjectsClient? = nil) {
        self.projectsClient = projects
        self.memoryService = memoryService
    }

    func organize() async {
        guard !learningBusy, learningPreference?.enabled == true, learningPreference?.available == true else { return }
        let id = organizeProject
        let scope: String
        if let id {
            guard let project = projects.first(where: { $0.id == id }) else { return }
            scope = project.name
        } else {
            scope = "Personal"
        }
        learningBusy = true
        organizing = true
        defer { learningBusy = false; organizing = false }
        organizeReceipt = nil
        mutationErrorMessage = nil
        do {
            let count = try await memoryService.organize(projectId: id)
            guard id == organizeProject else { return }
            switch count {
            case 0: organizeReceipt = "\(scope) · Nothing pending."
            case 1: organizeReceipt = "\(scope) · 1 pending memory prioritized."
            default: organizeReceipt = "\(scope) · \(count) pending memories prioritized."
            }
        } catch { mutationErrorMessage = "Could not organize memories for \(scope)." }
    }

    func loadOlderLearning() async {
        guard let cursor = learnedCursor, !learningBusy else { return }
        learningBusy = true
        loadingOlder = true
        defer { learningBusy = false; loadingOlder = false }
        do {
            let page = try await memoryService.learnedMemories(cursor: cursor)
            var existing = Set(learned.map(\.id))
            learned += page.memories.filter { existing.insert($0.id).inserted }
            learnedCursor = page.nextCursor == cursor ? nil : page.nextCursor?.nonEmptyCursor
        } catch { mutationErrorMessage = "Could not load older memories." }
    }

    private func loadOrganizeProjects() async {
        guard let projectsClient, learningPreference?.enabled == true, learningPreference?.available == true else {
            organizeProject = nil
            organizeReceipt = nil
            projects = []
            return
        }
        do {
            projects = try await projectsClient.list()
            if let organizeProject, !projects.contains(where: { $0.id == organizeProject }) {
                self.organizeProject = nil
            }
        } catch { learningError = "Could not refresh projects. Pull down to try again." }
    }

    private func reloadLearned() async {
        do {
            let page = try await memoryService.learnedMemories()
            learned = page.memories
            learnedCursor = page.nextCursor?.nonEmptyCursor
            hasLoadedLearning = true
            learnedError = nil
        } catch {
            learnedError = "Couldn’t load learned memories."
        }
    }

    private func reloadLearning() async {
        guard !learningBusy else { return }
        learningBusy = true
        defer { learningBusy = false }
        learningError = nil
        async let defaults = memoryService.chatDefault()
        async let preference = memoryService.learningPreference()
        do { freshDefault = try await defaults.fresh }
        catch { learningError = "Could not check the Fresh default. Pull down to try again." }
        do { learningPreference = try await preference }
        catch { learningError = "Could not check learning settings. Pull down to try again." }
        await loadOrganizeProjects()
        await reloadLearned()
    }

    func updateChatDefault(_ value: Bool) async {
        guard !learningBusy else { return }
        learningBusy = true
        defer { learningBusy = false }
        do { freshDefault = try await memoryService.setChatDefault(value).fresh }
        catch { mutationErrorMessage = "Could not update the default for new chats." }
    }

    func updateLearning(_ enabled: Bool) async {
        guard !learningBusy else { return }
        learningBusy = true
        defer { learningBusy = false }
        do {
            learningPreference = try await memoryService.setLearning(enabled)
            await loadOrganizeProjects()
        } catch { mutationErrorMessage = "Could not update learning preference." }
    }

    @discardableResult
    func changeLearned(_ id: String, content: String? = nil, pinned: Bool? = nil, state: String? = nil) async -> Bool {
        guard !learningBusy else { return false }
        learningBusy = true
        defer { learningBusy = false }
        do {
            try await memoryService.changeLearnedMemory(id, content: content, pinned: pinned, state: state)
            await reloadLearned()
            return true
        } catch {
            mutationErrorMessage = "Could not update this memory."
            return false
        }
    }

    func forgetLearned(_ id: String) async {
        guard !learningBusy else { return }
        learningBusy = true
        defer { learningBusy = false }
        do {
            try await memoryService.forgetLearnedMemory(id)
            learned.removeAll { $0.id == id }
            await reloadLearned()
        } catch { mutationErrorMessage = "Could not forget this memory." }
    }

    func loadIfNeeded() async {
        await initialLoad.value
    }

    func refresh() async {
        guard !learningBusy, !isMutating, !isLoading else { return }
        async let preferences: Void = reloadLearning()
        await loadFirstPage()
        if !trimmedSearchText.isEmpty { await loadSummary() }
        await preferences
    }

    func loadSummary() async {
        summaryGeneration += 1
        let generation = summaryGeneration
        isSummaryLoading = true

        do {
            let page = try await memoryService.listMemories(limit: 1)
            guard generation == summaryGeneration else { return }
            allTotal = page.total
        } catch {
            guard generation == summaryGeneration else { return }
        }

        if generation == summaryGeneration {
            isSummaryLoading = false
        }
    }

    func applySearch() async {
        let query = trimmedSearchText
        guard query != activeQuery else { return }
        await loadFirstPage(query: query)
    }

    func clearSearch() async {
        searchText = ""
        await loadFirstPage(query: "")
    }

    func loadFirstPage(query: String? = nil) async {
        let resolvedQuery = query ?? trimmedSearchText
        if resolvedQuery != activeQuery {
            // A failed search must never expose actions or a cursor from the previous query.
            memories = []
            nextCursor = nil
            total = 0
        }
        activeQuery = resolvedQuery
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        isLoadingMore = false
        pageErrorMessage = nil

        do {
            let page = try await memoryService.listMemories(
                query: resolvedQuery.isEmpty ? nil : resolvedQuery,
                limit: Self.pageSize
            )
            guard generation == loadGeneration else { return }
            hasLoadedSaved = true
            memories = page.memories.sortedByMemoryDate()
            total = page.total
            nextCursor = page.nextCursor
            if resolvedQuery.isEmpty {
                allTotal = page.total
                isSummaryLoading = false
                summaryGeneration += 1
            }
        } catch {
            guard generation == loadGeneration else { return }
            pageErrorMessage = error.localizedDescription
        }

        if generation == loadGeneration {
            isLoading = false
        }
    }

    func loadMore() async {
        guard let cursor = nextCursor, !cursor.isEmpty, !searchPending, !isLoading, !isLoadingMore, !isMutating else { return }
        loadGeneration += 1
        let generation = loadGeneration
        isLoadingMore = true
        pageErrorMessage = nil

        do {
            let page = try await memoryService.listMemories(
                query: activeQuery.isEmpty ? nil : activeQuery,
                limit: Self.pageSize,
                cursor: cursor
            )
            guard generation == loadGeneration else { return }
            var existingIds = Set(memories.map(\.id))
            let appended = page.memories.filter { existingIds.insert($0.id).inserted }
            memories = (memories + appended).sortedByMemoryDate()
            total = page.total
            self.nextCursor = page.nextCursor == cursor ? nil : page.nextCursor
        } catch NetworkError.apiError(let statusCode, _, let code)
            where statusCode == 400 && code == "INVALID_MEMORY_CURSOR" {
            guard generation == loadGeneration else { return }
            isLoadingMore = false
            self.nextCursor = nil
            await loadFirstPage(query: activeQuery)
            return
        } catch {
            guard generation == loadGeneration else { return }
            pageErrorMessage = error.localizedDescription
        }

        if generation == loadGeneration {
            isLoadingMore = false
        }
    }

    func validateMemoryText(_ text: String) -> String? {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.isEmpty {
            return "Memory content cannot be blank."
        }

        if normalized.count > Self.maxMemoryLength {
            return "Memory content cannot exceed \(Self.maxMemoryLength) characters."
        }

        if containsInvalidControlCharacters(normalized) {
            return "Memory content contains unsupported control characters."
        }

        return nil
    }

    func updateMemory(_ memory: Memory, content: String) async -> Bool {
        let normalized = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if let validationMessage = validateMemoryText(normalized) {
            editErrorMessage = validationMessage
            return false
        }

        busyMemoryId = memory.id
        editErrorMessage = nil
        mutationErrorMessage = nil
        loadGeneration += 1
        isLoading = false
        isLoadingMore = false

        do {
            let updated = try await memoryService.updateMemory(memoryId: memory.id, memory: normalized)
            let stillMatches = activeQuery.isEmpty || updated.content.localizedCaseInsensitiveContains(activeQuery)
            if stillMatches {
                memories.removeAll { $0.id == updated.id }
                memories.append(updated)
                memories = memories.sortedByMemoryDate()
            } else {
                memories.removeAll { $0.id == updated.id }
                total = max(0, total - 1)
            }
            busyMemoryId = nil
            return true
        } catch NetworkError.apiError(let statusCode, let message, let code) {
            if statusCode == 409 || code == "DUPLICATE_MEMORY" {
                editErrorMessage = "An identical memory already exists."
            } else if statusCode == 404 || code == "MEMORY_NOT_FOUND" {
                editErrorMessage = "This memory no longer exists."
                memories.removeAll { $0.id == memory.id }
                total = max(0, total - 1)
                allTotal = max(0, allTotal - 1)
            } else {
                editErrorMessage = message ?? "This memory could not be updated. Try again."
            }
        } catch {
            editErrorMessage = "This memory could not be updated. Try again."
        }

        busyMemoryId = nil
        return false
    }

    func deleteMemory(_ memory: Memory) async {
        busyMemoryId = memory.id
        mutationErrorMessage = nil
        loadGeneration += 1
        isLoading = false
        isLoadingMore = false

        do {
            try await memoryService.deleteMemory(memoryId: memory.id)
            memories.removeAll { $0.id == memory.id }
            total = max(0, total - 1)
            allTotal = max(0, allTotal - 1)
            nextCursor = memories.count < total ? nextCursor : nil
        } catch NetworkError.apiError(let statusCode, _, let code) where statusCode == 404 || code == "MEMORY_NOT_FOUND" {
            memories.removeAll { $0.id == memory.id }
            total = max(0, total - 1)
            allTotal = max(0, allTotal - 1)
            mutationErrorMessage = "That memory was already removed."
        } catch {
            mutationErrorMessage = "The memory could not be deleted. Try again."
        }

        busyMemoryId = nil
    }

    func clearAllMemories() async {
        guard canClearSaved else { return }
        busyMemoryId = "clear"
        mutationErrorMessage = nil
        loadGeneration += 1
        isLoading = false
        isLoadingMore = false

        do {
            _ = try await memoryService.clearMemories()
            memories = []
            total = 0
            allTotal = 0
            nextCursor = nil
            pageErrorMessage = nil
        } catch {
            mutationErrorMessage = "Memories could not be cleared. Try again."
        }

        busyMemoryId = nil
    }

    func clearMutationError() {
        mutationErrorMessage = nil
        editErrorMessage = nil
    }

    private func containsInvalidControlCharacters(_ content: String) -> Bool {
        content.unicodeScalars.contains { scalar in
            scalar.value <= 0x1f && scalar.value != 0x09 && scalar.value != 0x0a && scalar.value != 0x0d
        }
    }
}

private extension String {
    var nonEmptyCursor: String? { isEmpty ? nil : self }
}

private extension Array where Element == Memory {
    func sortedByMemoryDate() -> [Memory] {
        sorted { left, right in
            let leftUpdated = left.updatedAtDate ?? .distantPast
            let rightUpdated = right.updatedAtDate ?? .distantPast
            if leftUpdated != rightUpdated {
                return leftUpdated > rightUpdated
            }

            let leftCreated = left.createdAtDate ?? .distantPast
            let rightCreated = right.createdAtDate ?? .distantPast
            if leftCreated != rightCreated {
                return leftCreated > rightCreated
            }

            return left.id < right.id
        }
    }
}
