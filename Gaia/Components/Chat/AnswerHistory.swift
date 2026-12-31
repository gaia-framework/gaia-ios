import Foundation
import GaiaSDK

extension MessageContentItem {
    var isCompletedAnswer: Bool {
        type == "tool_invocation" && toolId == "interactiveAnswers" && functionName == "present_ui"
            && status == "completed" && pendingApproval == nil
    }
}

struct AnswerPart: Equatable {
    let message: String?
    let invocation: String
    let controls: [InteractiveAnswer.Node]
}

struct AnswerEntry: Equatable {
    struct Link: Hashable {
        let message: String
        let invocation: String
    }

    let anchor: Link
    var answer: InteractiveAnswer
    var parts: [AnswerPart]
    var previous: Link?
    var earlier: [AnswerPart] = []
    var newer: Link?
}

struct MessageAnswers {
    var entries: [String: AnswerEntry] = [:]
    var appended = Set<String>()
    var admitted = Set<String>()
    var firstOverflow: Int?

    init(_ message: ChatMessage) {
        guard !message.isUser, message.isAssistantRole, !message.isVoiceMessage else { return }
        var count = 0
        var nodes = 0
        var items = 0
        var bytes = 0
        var previous: String?
        for item in message.content {
            let previousID = previous
            previous = nil // Even hidden content separates consecutive calls.
            guard item.isCompletedAnswer else { continue }
            count += 1
            let id = item.toolInvocationId ?? ""
            guard count <= 4 else {
                firstOverflow = count
                break
            }
            guard !id.isEmpty, !message.duplicateAnswerIDs.contains(id), admitted.insert(id).inserted,
                  let answer = InteractiveAnswer.parse(item.displayResult) else { continue }
            guard nodes + answer.nodes.count <= 64, items + answer.itemCount <= 160,
                  bytes + answer.bytes <= 32 * 1024 else {
                admitted.remove(id)
                firstOverflow = count
                break
            }
            nodes += answer.nodes.count
            items += answer.itemCount
            bytes += answer.bytes
            let part = AnswerPart(message: message.isPending ? nil : message.backendMessageId,
                                  invocation: id, controls: answer.controls)
            if let previousID, var entry = entries[previousID], !entry.parts.contains(where: { $0.invocation == id }),
               let combined = entry.answer.appending(answer) {
                entry.answer = combined
                entry.parts.append(part)
                entries[previousID] = entry
                appended.insert(id)
                previous = previousID
            } else {
                entries[id] = AnswerEntry(anchor: .init(message: message.id, invocation: id), answer: answer, parts: [part])
                previous = id
            }
        }
    }
}

/// Chat re-renders on every delta. Reuse settled projections only within
/// the current window while retaining the original adjacency of tool calls.
final class AnswerHistory {
    private struct Cached {
        let content: [MessageContentItem]
        let message: String?
        let duplicates: Set<String>
        let projection: MessageAnswers
    }
    private var cache: [String: Cached] = [:]

    func index(_ messages: ArraySlice<ChatMessage>) -> [String: MessageAnswers] {
        var result = [String: MessageAnswers]()
        var next = [String: Cached]()
        var last: AnswerEntry?
        for message in messages where !message.isUser && message.isAssistantRole && !message.isVoiceMessage {
            let content = message.content.lazy.filter(\.isCompletedAnswer).prefix(4)
            guard !content.isEmpty else { continue }
            var projection: MessageAnswers
            if !message.isPending, let cached = cache[message.id], cached.content == message.content, cached.duplicates == message.duplicateAnswerIDs,
               cached.message == message.backendMessageId {
                projection = cached.projection
                next[message.id] = cached
            } else {
                projection = MessageAnswers(message)
                if !message.isPending {
                    next[message.id] = Cached(content: message.content, message: message.backendMessageId, duplicates: message.duplicateAnswerIDs, projection: projection)
                }
            }
            var prior = last
            for item in content {
                guard let id = item.toolInvocationId, var entry = projection.entries[id] else { continue }
                if entry.answer.revises, let previous = prior {
                    entry.previous = previous.anchor
                    entry.earlier = previous.parts
                    result[previous.anchor.message]?.entries[previous.anchor.invocation]?.newer = entry.anchor
                    projection.entries[id] = entry
                    prior = nil
                }
                last = entry
            }
            result[message.id] = projection
        }
        cache = next
        return result
    }
}
