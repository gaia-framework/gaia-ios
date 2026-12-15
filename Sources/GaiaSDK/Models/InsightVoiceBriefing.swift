import Foundation

/// Prompts are local constants. Only an accepted, single-use offer can supply spoken details.
public enum InsightCallOffer: Sendable {
    case review
    case briefing(InsightVoiceBriefing)

    public var prompt: String {
        switch self {
        case .review: "You have an update. Tap Review Insights to take a look."
        case .briefing: InsightVoiceBriefing.prompt
        }
    }
}

public struct InsightVoiceBriefing: Sendable {
    public enum Answer: String, Encodable, Sendable { case accept, decline }

    public static let prompt = "I have a short briefing for you. Would you like to hear it?"
    public let count: Int
    let conversationId: String
    let sessionId: String
    let offerId: String
}

struct InsightVoiceResponse: Decodable {
    let announcement: String?
    let offerId: String?
    let count: Int?
    let briefing: String?

    func offer(conversationId: String, sessionId: String, enabled: Bool) throws -> InsightCallOffer? {
        guard briefing == nil else { throw NetworkError.invalidResponse }
        if offerId == nil, count == nil {
            guard let announcement, !announcement.isEmpty else { return nil }
            guard announcement != InsightVoiceBriefing.prompt else { throw NetworkError.invalidResponse }
            return .review
        }
        guard enabled, let offerId, UUID(uuidString: offerId) != nil, let count, (1...5).contains(count),
              announcement == InsightVoiceBriefing.prompt else { throw NetworkError.invalidResponse }
        return .briefing(.init(count: count, conversationId: conversationId, sessionId: sessionId, offerId: offerId))
    }

    func details(for answer: InsightVoiceBriefing.Answer) throws -> String? {
        guard announcement == nil, offerId == nil, count == nil else { throw NetworkError.invalidResponse }
        guard let briefing else { return nil }
        guard answer == .accept, (1...1200).contains(briefing.utf16.count),
              !briefing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw NetworkError.invalidResponse }
        return briefing
    }
}
