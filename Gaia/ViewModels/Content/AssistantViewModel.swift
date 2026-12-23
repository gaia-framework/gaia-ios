import GaiaSDK
import SwiftUI
import Foundation

@MainActor
class AssistantViewModel: ObservableObject {
    private var assistantService: AssistantService?
    
    @Published var assistants: [Assistant] = []
    @Published var errorMessage: String?
    @Published var isLoading: Bool = false
    @Published private(set) var savingDelegation = Set<String>()
    private var listRevision = 0
    
    init(services: ServiceBundle) {
        self.assistantService = services.assistantService
    }
    
    /// Fetch all assistants from API
    func fetchAssistants() async {
        isLoading = true
        listRevision += 1
        let revision = listRevision
        defer {
            isLoading = false
        }

        do {
            guard let assistantService = assistantService else {
                throw NSError(domain: "MissingAssistantService", code: -1, userInfo: nil)
            }

            let fetchedAssistants = try await assistantService.getAssistants()
            guard listRevision == revision else { return }
            assistants = fetchedAssistants.sorted { $0.createdAt > $1.createdAt }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
    
    /// Refresh the assistant list
    func refreshAssistants() {
        Task {
            await fetchAssistants()
        }
    }
    
    /// Create a new assistant
    func createAssistant(
        name: String,
        model: String,
        description: String,
        instructions: String,
        tools: [AssistantToolReference]?,
        delegation: DelegationSettings? = nil
    ) async {
        do {
            guard let assistantService = assistantService else {
                throw NSError(domain: "MissingAssistantService", code: -1, userInfo: nil)
            }

            let params = CreateAssistantParams(
                name: name,
                description: description,
                model: model,
                instructions: instructions,
                tools: tools,
                delegation: delegation
            )

            let newAssistant = try await assistantService.createAssistant(params: params)
            assistants = ([newAssistant] + assistants).sorted { $0.createdAt > $1.createdAt }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
    
    func setDelegation(id: String, value: DelegationSettings) async {
        guard !savingDelegation.contains(id), let assistantService else { return }
        savingDelegation.insert(id)
        defer { savingDelegation.remove(id) }
        do {
            let saved = try await assistantService.updateDelegation(id: id, value: value)
            guard saved.id == id else { throw NetworkError.invalidResponse }
            listRevision += 1
            if let index = assistants.firstIndex(where: { $0.id == id }) { assistants[index] = saved }
            else { assistants.append(saved) }
            errorMessage = nil
        } catch {
            errorMessage = "Assistant setting was not confirmed. Refresh before starting a chat."
            // A fresh chat also reads this assistant directly; the cached list is never permission authority.
            await fetchAssistants()
        }
    }

    /// Delete a specific assistant
    func deleteAssistant(at offsets: IndexSet) {
        Task {
            for index in offsets {
                let assistantId = assistants[index].id
                do {
                    guard let assistantService = assistantService else {
                        throw NSError(domain: "MissingAssistantService", code: -1, userInfo: nil)
                    }
                    
                    try await assistantService.deleteAssistant(id: assistantId)
                    
                    DispatchQueue.main.async {
                        self.assistants.remove(at: index)
                    }
                } catch {
                    self.errorMessage = error.localizedDescription
                    print("Error deleting assistant: \(error.localizedDescription)")
                }
            }
        }
    }
    
    /// Delete multiple assistants by ID
    func deleteAssistants(assistantIDs: [String]) async {
        for id in assistantIDs {
            do {
                guard let assistantService = assistantService else {
                    throw NSError(domain: "MissingAssistantService", code: -1, userInfo: nil)
                }
                
                try await assistantService.deleteAssistant(id: id)
            } catch {
                self.errorMessage = error.localizedDescription
                print("Error deleting assistant: \(error.localizedDescription)")
            }
        }
        
        assistants.removeAll { assistantIDs.contains($0.id) }
    }

    
    /// Delete selected assistants
    func deleteSelectedAssistants(_ selectedAssistants: Set<String>) {
        assistants.removeAll { selectedAssistants.contains($0.id) }
    }
}
