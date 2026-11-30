import GaiaSDK
import SwiftUI
import Foundation

@MainActor
class ChatsViewModel: ObservableObject {
    private var conversationService: ConversationService?
    
    @Published var chats: [Chat] = []
    @Published var errorMessage: String?
    @Published var isLoading: Bool = false
    
    init(services: ServiceBundle) {
        self.conversationService = services.conversationService
    }
    
    func fetchChats() {
        isLoading = true
        
        Task {
            do {
                guard let conversationService = conversationService else {
                    throw NSError(domain: "MissingConversationService", code: -1, userInfo: nil)
                }
                
                let fetchedChats = try await conversationService.fetchChats()
                
                // Sort them by date descending
                let sortedChats = fetchedChats.sorted {
                    let date1 = $0.activityDate ?? $0.createdDate ?? .distantPast
                    let date2 = $1.activityDate ?? $1.createdDate ?? .distantPast
                    return date1 > date2
                }
                
                self.chats = sortedChats
                print("Fetched chats: \(sortedChats)")
            } catch {
                self.errorMessage = error.localizedDescription
                print("Error fetching chats: \(error.localizedDescription)")
            }
            
            self.isLoading = false
        }
    }
    
    func refreshChats() {
        fetchChats()
    }
    
    func deleteChat(at offsets: IndexSet) {
        chats.remove(atOffsets: offsets)
    }
    
    func deleteChats(chatIDs: [String]) {
        // Multiple chats deletion logic
        chats.removeAll { chat in
            chatIDs.contains(chat.id)
        }
    }
    
    func deleteSelectedChats(_ selectedChats: Set<String>) {
        chats.removeAll { selectedChats.contains($0.id) }
    }
}
