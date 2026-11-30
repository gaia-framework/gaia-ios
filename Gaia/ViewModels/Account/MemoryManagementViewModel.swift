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

    var hasLoaded: Bool {
        !memories.isEmpty || total > 0 || pageErrorMessage != nil
    }

    var isMutating: Bool {
        busyMemoryId != nil
    }

    var trimmedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    init(services: ServiceBundle) {
        self.memoryService = services.memoryService
    }

    func initialLoad() async {
        await loadSummary()
        await loadFirstPage()
    }

    func refresh() async {
        await loadSummary()
        await loadFirstPage()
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
        guard let cursor = nextCursor, !cursor.isEmpty, !isLoadingMore, !isMutating else { return }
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
            let existingIds = Set(memories.map(\.id))
            let appended = page.memories.filter { !existingIds.contains($0.id) }
            memories = (memories + appended).sortedByMemoryDate()
            total = page.total
            self.nextCursor = page.nextCursor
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
