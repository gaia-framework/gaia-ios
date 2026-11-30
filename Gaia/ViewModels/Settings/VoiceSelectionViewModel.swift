import GaiaSDK
import SwiftUI

@MainActor
class VoiceSelectionViewModel: ObservableObject {
    @Published var voices: [Voice] = []
    @Published var isLoading: Bool = false
    @Published var errorMessage: String?
    
    private var speechService: SpeechService?
    
    init(services: ServiceBundle) {
        self.speechService = services.speechService
        
        fetchVoices()
    }
    
    func fetchVoices() {
        guard !isLoading else { return }
        errorMessage = nil
        isLoading = true
        
        Task {
            do {
                guard let speechService = speechService else {
                    throw NSError(domain: "SpeechServiceError", code: -1,
                                  userInfo: [NSLocalizedDescriptionKey: "No SpeechService available"])
                }
                
                let fetchedVoices = try await speechService.fetchVoices()
                self.voices = fetchedVoices
                
            } catch {
                self.errorMessage = error.localizedDescription
                print("Error fetching voices: \(error.localizedDescription)")
            }
            
            self.isLoading = false
        }
    }
}
