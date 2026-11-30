import Foundation
import SwiftUI

@MainActor
class ModelSelectionViewModel: ObservableObject {
    @Published var models: [IdentifiableModel] = []
    @Published var isLoading: Bool = false
    @Published var errorMessage: String?
    
    private var modelService: ModelService?
    
    init(services: ServiceBundle) {
        self.modelService = services.modelService
        
        fetchModels()
    }
    
    func fetchModels() {
        isLoading = true
        
        Task {
            do {
                guard let modelService = modelService else {
                    throw NSError(domain: "MissingModelService", code: -1, userInfo: nil)
                }

                let fetchedModels = try await modelService.fetchModels()
                self.models = fetchedModels
            } catch {
                self.errorMessage = error.localizedDescription
                print("Error fetching models: \(error.localizedDescription)")
            }
            
            self.isLoading = false
        }
    }
}
