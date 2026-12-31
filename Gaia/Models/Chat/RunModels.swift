import GaiaSDK
import Foundation

struct RunApprovalToolIdentity: Codable, Equatable {
    let toolInvocationId: String?
    let contentItemId: String?

    func matches(_ item: MessageContentItem) -> Bool {
        if let toolInvocationId, !toolInvocationId.isEmpty,
           let itemId = item.toolInvocationId, !itemId.isEmpty {
            return toolInvocationId == itemId
        }
        return contentItemId?.isEmpty == false && contentItemId == item.contentItemId
    }
}

// Local receipt only: never persist tool arguments, results, or approval summaries.
struct RunApprovalAcknowledgment: Codable, Equatable {
    let runId: String
    let approvalRequestId: String
    let toolStatus: String
    var tools: [RunApprovalToolIdentity]

    func applying(to item: MessageContentItem, messageRunId: String?) -> MessageContentItem {
        guard item.type == "tool_invocation",
              messageRunId == nil || messageRunId == runId,
              item.pendingApproval == nil || item.pendingApproval?.approvalRequestId == approvalRequestId,
              item.pendingApproval?.approvalRequestId == approvalRequestId || tools.contains(where: { $0.matches(item) }) else { return item }
        var acknowledged = item
        acknowledged.status = toolStatus
        acknowledged.pendingApproval = nil
        return ChatMessage.mergedToolInvocation(existing: item, incoming: acknowledged)
    }
}

// Submission errors are ambiguous until recovery confirms that the same request is pending.
struct RunApprovalDecisionState {
    private struct Key: Hashable {
        let runId: String
        let approvalRequestId: String
    }
    private var blockedIds = Set<Key>()
    private var resolvedIds = Set<Key>()
    private var submittedTools: [Key: [RunApprovalToolIdentity]] = [:]
    private var acknowledgments: [RunApprovalAcknowledgment] = []

    mutating func begin(_ id: String, runId: String, tools: [RunApprovalToolIdentity] = [], expectedToolCount: Int? = nil) {
        let key = Key(runId: runId, approvalRequestId: id)
        blockedIds.insert(key)
        submittedTools[key] = expectedToolCount == nil || expectedToolCount == tools.count ? tools : []
    }
    mutating func acknowledge(_ id: String, runId: String, toolStatus: String = "approved", tools: [RunApprovalToolIdentity] = []) {
        let key = Key(runId: runId, approvalRequestId: id)
        blockedIds.insert(key)
        submittedTools.removeValue(forKey: key)
        if let index = acknowledgments.firstIndex(where: { $0.runId == runId && $0.approvalRequestId == id }) {
            for tool in tools where !acknowledgments[index].tools.contains(tool) {
                acknowledgments[index].tools.append(tool)
            }
        } else {
            acknowledgments.append(RunApprovalAcknowledgment(runId: runId, approvalRequestId: id, toolStatus: toolStatus, tools: tools))
        }
    }

    func receipts(for runId: String) -> [RunApprovalAcknowledgment] {
        acknowledgments.filter { $0.runId == runId }
    }

    func uncertainApprovalIds(for runId: String) -> [String] {
        submittedTools.keys.filter { $0.runId == runId }.map(\.approvalRequestId).sorted()
    }

    mutating func reconcileResolvedTools(_ items: [MessageContentItem], runId: String) -> [String] {
        func resolvedTool(_ tool: RunApprovalToolIdentity, for key: Key) -> Bool {
            items.contains { item in
                item.type == "tool_invocation" && tool.matches(item)
                    && (item.pendingApproval == nil || item.pendingApproval?.approvalRequestId == key.approvalRequestId)
                    && ["approved", "executing", "completed", "failed", "rejected", "denied", "cancelled"].contains(item.status ?? "")
            }
        }
        let resolved = submittedTools.filter { key, tools in
            key.runId == runId && !tools.isEmpty && tools.allSatisfy { resolvedTool($0, for: key) }
        }.keys
        for key in resolved {
            submittedTools.removeValue(forKey: key)
            resolvedIds.insert(key)
        }
        return resolved.map(\.approvalRequestId)
    }

    mutating func restore(_ receipts: [RunApprovalAcknowledgment], runId: String) {
        for receipt in receipts where receipt.runId == runId && ["approved", "rejected"].contains(receipt.toolStatus) {
            acknowledge(receipt.approvalRequestId, runId: runId, toolStatus: receipt.toolStatus, tools: receipt.tools)
        }
    }

    func applyingAcknowledgments(to messages: [ChatMessage]) -> [ChatMessage] {
        func apply(_ item: MessageContentItem, runId: String?) -> MessageContentItem {
            acknowledgments.reduce(item) { $1.applying(to: $0, messageRunId: runId) }
        }
        return messages.map { message in
            guard !message.isUser && !message.isRealtime else { return message }
            var result = message
            result.content = message.content.map { apply($0, runId: message.runId) }
            return result
        }
    }

    func actionable(_ approval: PendingRunApproval?, runId: String) -> PendingRunApproval? {
        guard let approval, approval.status == .pending,
              !blockedIds.contains(Key(runId: runId, approvalRequestId: approval.approvalRequestId)) else { return nil }
        return approval
    }

    mutating func recover(_ approval: PendingRunApproval?, runId: String) -> PendingRunApproval? {
        guard let approval else { return nil }
        let key = Key(runId: runId, approvalRequestId: approval.approvalRequestId)
        guard !resolvedIds.contains(key),
              !acknowledgments.contains(where: { $0.runId == runId && $0.approvalRequestId == approval.approvalRequestId }) else { return nil }
        submittedTools.removeValue(forKey: key)
        blockedIds.remove(key)
        return actionable(approval, runId: runId)
    }
}

enum UserEventPayloadMapper {
    static func conversationSummary(from event: UserEvent) -> UserConversationSummaryProjection? {
        guard let payloadObject = event.payload.objectValue,
              let summary = payloadObject["summary"] else {
            return nil
        }

        guard let data = try? JSONEncoder().encode(summary),
              let projection = try? JSONDecoder().decode(UserConversationSummaryProjection.self, from: data) else {
            return nil
        }

        return projection
    }

    static func notification(from event: UserEvent) -> AppNotification? {
        guard let payloadObject = event.payload.objectValue else {
            return nil
        }

        let candidate = payloadObject["notification"] ?? event.payload
        guard let data = try? JSONEncoder().encode(candidate),
              let notification = try? JSONDecoder().decode(AppNotification.self, from: data) else {
            return nil
        }

        return notification
    }

    static func notificationId(from event: UserEvent) -> String? {
        event.payload.objectValue?["notificationId"]?.stringValue
    }

    static func updatedAt(from event: UserEvent) -> String? {
        event.payload.objectValue?["updatedAt"]?.stringValue
    }

    static func notificationAllRead(from event: UserEvent) -> NotificationAllReadPayload? {
        guard let data = try? JSONEncoder().encode(event.payload),
              let payload = try? JSONDecoder().decode(NotificationAllReadPayload.self, from: data) else {
            return nil
        }

        return payload
    }
}
