import Foundation

struct LocalConversationActivity: Equatable {
    let conversationId: String
    let title: String
    let model: String
    let activityAt: String
    let createdAt: String?
    let assistantId: String?
}