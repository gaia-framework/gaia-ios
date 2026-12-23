import Foundation

struct ConversationPinRequest: Encodable {
    let pinned: Bool
    let pinRevision: Int
    let clientMutationId: String
}

public struct ConversationSource: Codable, Equatable, Sendable {
    public let conversationId: String
    public let messageId: String
    public let title: String
    public let timestamp: String?

    public init(conversationId: String, messageId: String, title: String, timestamp: String? = nil) {
        self.conversationId = conversationId
        self.messageId = messageId
        self.title = title
        self.timestamp = timestamp
    }

    /// Some earlier servers encoded missing conversation dates as the Unix epoch.
    /// Preserve the wire value for round trips, but never present it as a discussion date.
    public static func displayDate(for timestamp: String?) -> Date? {
        guard let timestamp, let date = ExactDate.instant(timestamp),
              date.timeIntervalSince1970 != 0 else { return nil }
        return date
    }

    public static func matchingSnapshot(
        incoming: [Self]?, incomingMessageId: String?, retained: [Self]?, retainedMessageId: String?
    ) -> [Self]? {
        guard let incomingMessageId, incomingMessageId == retainedMessageId else { return incoming }
        return incoming ?? retained
    }
}

public enum MessagePageAnchor: Sendable, Equatable {
    case latest
    case before(String)
    case after(String)
    case around(String)
    case source(messageId: String, sourceConversationId: String, answerMessageId: String)
}

public struct MessagePage: Decodable, Sendable {
    public let messages: [Message]
    public let olderCursor: String?
    public let newerCursor: String?
    public let latestMessageSequence: Int?
    public let atLatest: Bool
}

/// Retain complete pages so the cursors at both edges stay valid after eviction.
/// Array order follows the server, including legacy rows with a null sequence.
public struct MessagePageWindow: Sendable {
    private var pages: [MessagePage] = []
    public init() {}
    public var olderCursor: String? { pages.first?.olderCursor }
    public var newerCursor: String? { pages.last?.newerCursor }
    public var atLatest: Bool { pages.last?.atLatest == true }
    public var isEmpty: Bool { pages.isEmpty }
    public var messages: [Message] {
        var seen = Set<String>()
        return pages.flatMap(\.messages).filter { seen.insert($0.id).inserted }
    }

    public mutating func apply(_ page: MessagePage, for anchor: MessagePageAnchor) throws {
        switch anchor {
        case .before(let cursor):
            guard cursor == olderCursor, cursor != page.olderCursor else { throw NetworkError.invalidResponse }
            pages.insert(page, at: 0)
            if pages.count > 3 { pages.removeLast() }
        case .after(let cursor):
            guard cursor == newerCursor, cursor != page.newerCursor else { throw NetworkError.invalidResponse }
            pages.append(page)
            if pages.count > 3 { pages.removeFirst() }
        default:
            pages = [page]
        }
    }
}
