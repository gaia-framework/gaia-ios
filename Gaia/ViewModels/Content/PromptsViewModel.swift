import GaiaSDK
import Foundation

@MainActor
final class PromptsViewModel: ObservableObject {
    @Published private(set) var prompts: [Prompt] = []
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?

    private let promptsService: PromptsService
    private let dateFormatter = ISO8601DateFormatter()

    init(services: ServiceBundle) {
        self.promptsService = services.promptsService
    }

    func fetchPrompts() async {
        isLoading = true
        defer { isLoading = false }

        do {
            prompts = sortPrompts(try await promptsService.listPrompts())
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func createPrompt(
        name: String,
        description: String,
        content: [PromptContentPiece]
    ) async throws -> Prompt {
        let prompt = try await promptsService.createPrompt(
            name: name,
            description: description,
            content: content
        )
        prompts = sortPrompts([prompt] + prompts)
        return prompt
    }

    func updatePrompt(
        id: String,
        name: String,
        description: String,
        content: [PromptContentPiece]
    ) async throws -> Prompt {
        let updatedPrompt = try await promptsService.updatePrompt(
            id: id,
            name: name,
            description: description,
            content: content
        )

        prompts = sortPrompts(prompts.map { $0.id == updatedPrompt.id ? updatedPrompt : $0 })
        return updatedPrompt
    }

    func deletePrompt(id: String) async throws {
        try await promptsService.deletePrompt(id: id)
        prompts.removeAll { $0.id == id }
    }

    private func sortPrompts(_ prompts: [Prompt]) -> [Prompt] {
        prompts.sorted { lhs, rhs in
            parsedDate(lhs.createdAt) > parsedDate(rhs.createdAt)
        }
    }

    private func parsedDate(_ value: String) -> Date {
        dateFormatter.date(from: value) ?? .distantPast
    }
}
