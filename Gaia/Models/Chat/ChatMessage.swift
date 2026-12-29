//
//  ChatMessage.swift
//  Gaia
//
//  Created by GAIA Framework on 5/18/24.
//

import GaiaSDK
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import PhotosUI

extension MessageContentItem {
    // Reserve even partial updates for the owning message. Rendering still requires a complete, valid call.
    var isInteractiveAnswerTool: Bool {
        type == "tool_invocation" && (toolId == "interactiveAnswers" || functionName == "present_ui")
    }
}

struct ChatMessage: Identifiable, Equatable {
    let id: String
    var content: [MessageContentItem]
    let isUser: Bool
    var isAssistantRole = true
    var duplicateAnswerIDs = Set<String>()
    let images: [UIImage]
    var sequence: Int?
    var streamingReasoningText: String
    var isPending: Bool
    var isIncomplete: Bool
    var isRunCancelled: Bool
    var runId: String?
    var backendMessageId: String?
    var pendingApproval: PendingRunApproval?
    var isRealtime: Bool
    var realtime: MessageRealtimeMetadata?
    var voice: MessageVoiceMetadata?
    var realtimePreviousEntryId: String?
    var realtimeEntryIndex: Int?
    var realtimePreviousItemId: String?
    var realtimeReceivedSequence: Int?
    var realtimeDisplayMessageId: String?
    var realtimeInteractionUserItemId: String?
    var legacyImageURLs: [URL] = []
    var conversationSources: [ConversationSource]?
    var webSources: MessageWebSources?

    var isVoiceMessage: Bool { isRealtime || voice != nil }

    var message: String {
        get {
            content
                .filter { $0.type == "text" }
                .compactMap(\.text)
                .joined(separator: "\n")
        }
        set {
            replaceTextContent(with: newValue)
        }
    }

    var reasoningText: String {
        get {
            streamingReasoningText
        }
        set {
            streamingReasoningText = newValue
        }
    }

    var persistedReasoningItems: [MessageContentItem] {
        content.filter { $0.type == "reasoning_text" }
    }

    var intermediateMessages: [String] {
        get {
            content
                .filter { $0.type == "intermediate_text" }
                .compactMap(\.text)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        set {
            replaceIntermediateMessages(with: newValue)
        }
    }

    var toolInvocationItems: [MessageContentItem] {
        content.filter { $0.type == "tool_invocation" }
    }

    var isEmptySettledRunRow: Bool {
        !isUser && !isRealtime && runId != nil
            && !isPending && !isIncomplete && !isRunCancelled && pendingApproval == nil
            && images.isEmpty && legacyImageURLs.isEmpty && (conversationSources?.isEmpty ?? true) && content.isEmpty && (webSources?.viewableEntries.isEmpty ?? true)
            && streamingReasoningText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var intermediateText: String {
        intermediateMessages.joined(separator: "\n\n")
    }

    init(
        id: String = UUID().uuidString,
        message: String,
        isUser: Bool,
        images: [UIImage] = [],
        sequence: Int? = nil,
        content: [MessageContentItem]? = nil,
        reasoningText _: String = "",
        intermediateText: String = "",
        intermediateMessages: [String] = [],
        isPending: Bool = false,
        isIncomplete: Bool = false,
        isRunCancelled: Bool = false,
        runId: String? = nil,
        backendMessageId: String? = nil,
        pendingApproval: PendingRunApproval? = nil,
        isRealtime: Bool = false,
        realtime: MessageRealtimeMetadata? = nil,
        voice: MessageVoiceMetadata? = nil,
        realtimePreviousEntryId: String? = nil,
        realtimeEntryIndex: Int? = nil,
        realtimePreviousItemId: String? = nil,
        realtimeReceivedSequence: Int? = nil,
        realtimeDisplayMessageId: String? = nil,
        realtimeInteractionUserItemId: String? = nil,
        webSources: MessageWebSources? = nil,
        conversationSources: [ConversationSource]? = nil
    ) {
        self.id = id
        self.isUser = isUser
        self.images = images
        self.sequence = sequence
        self.streamingReasoningText = ""
        if let content {
            self.content = Self.normalizedContentItems(content)
        } else {
            var builtContent: [MessageContentItem] = []

            let normalizedIntermediateMessages: [String]
            if intermediateMessages.isEmpty {
                let trimmedIntermediate = intermediateText.trimmingCharacters(in: .whitespacesAndNewlines)
                normalizedIntermediateMessages = trimmedIntermediate.isEmpty ? [] : [trimmedIntermediate]
            } else {
                normalizedIntermediateMessages = intermediateMessages
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            }

            builtContent.append(contentsOf: normalizedIntermediateMessages.map {
                MessageContentItem(type: "intermediate_text", text: $0, url: nil)
            })

            let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedMessage.isEmpty || isUser {
                builtContent.append(MessageContentItem(type: "text", text: message, url: nil))
            }

            self.content = builtContent
        }
        self.isPending = isPending
        self.isIncomplete = isIncomplete
        self.isRunCancelled = isRunCancelled
        self.runId = runId
        self.backendMessageId = backendMessageId
        self.pendingApproval = pendingApproval
        self.isRealtime = isRealtime || realtime != nil || realtimeDisplayMessageId != nil || realtimeInteractionUserItemId != nil
        self.realtime = realtime
        self.voice = voice
        self.realtimePreviousEntryId = realtimePreviousEntryId
        self.realtimeEntryIndex = realtimeEntryIndex
        self.realtimePreviousItemId = realtimePreviousItemId
        self.realtimeReceivedSequence = realtimeReceivedSequence
        self.realtimeDisplayMessageId = realtimeDisplayMessageId
        self.realtimeInteractionUserItemId = realtimeInteractionUserItemId
        self.webSources = webSources
        self.conversationSources = conversationSources
    }

    init(apiMessage: Message, images: [UIImage] = []) {
        self.init(id: apiMessage.id,
                  message: apiMessage.content.filter { $0.type == "text" }.compactMap(\.text).joined(separator: "\n"),
                  isUser: apiMessage.role == "user", images: images, sequence: apiMessage.sequence,
                  content: apiMessage.content, runId: apiMessage.runId, backendMessageId: apiMessage.id,
                  realtime: apiMessage.realtime, voice: apiMessage.voice, webSources: apiMessage.webSources)
        isAssistantRole = apiMessage.role == "assistant"
        conversationSources = apiMessage.conversationSources
        if images.isEmpty {
            let items = apiMessage.content.filter { $0.type == "image" }
            var seen = Set(items.filter { $0.mediaId != nil }.compactMap(\.url))
            let paths = items.filter { $0.mediaId == nil }.compactMap(\.url) + (apiMessage.images?.compactMap(\.path) ?? [])
            legacyImageURLs = paths.filter { seen.insert($0).inserted }.compactMap(URL.init(string:))
        }
        // Saved duplicates must not be conflated with live deltas for one invocation.
        let ids = Set(apiMessage.content.lazy.filter(\.isCompletedAnswer).prefix(4).compactMap(\.toolInvocationId))
        if !ids.isEmpty {
            var seen = Set<String>()
            for item in apiMessage.content where item.type == "tool_invocation" {
                if let id = item.toolInvocationId, ids.contains(id), !seen.insert(id).inserted { duplicateAnswerIDs.insert(id) }
            }
        }
    }

    mutating func replaceTextContent(with text: String) {
        content.removeAll { $0.type == "text" }

        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedText.isEmpty || isUser {
            content.append(MessageContentItem(type: "text", text: text, url: nil))
        }
    }

    mutating func appendTextDelta(_ delta: String) {
        guard !delta.isEmpty else {
            return
        }

        if let index = content.lastIndex(where: { $0.type == "text" }) {
            let existing = content[index].text ?? ""
            content[index].text = existing + delta
        } else {
            content.append(MessageContentItem(type: "text", text: delta, url: nil))
        }
    }

    mutating func upsertTextDelta(_ delta: String, contentItemId: String?) {
        guard !delta.isEmpty else {
            return
        }

        if let contentItemId,
           let index = content.firstIndex(where: { $0.type == "text" && $0.contentItemId == contentItemId }) {
            let existing = content[index].text ?? ""
            content[index].text = existing + delta
            return
        }

        if let index = content.lastIndex(where: { $0.type == "text" && (contentItemId == nil || $0.contentItemId == nil) }) {
            let existing = content[index].text ?? ""
            content[index].text = existing + delta
            if let contentItemId {
                content[index].contentItemId = contentItemId
            }
            return
        }

        content.append(MessageContentItem(type: "text", text: delta, url: nil, contentItemId: contentItemId))
    }

    mutating func replaceIntermediateMessages(with messages: [String]) {
        let normalizedMessages = messages
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let nonIntermediateContent = content.filter { $0.type != "intermediate_text" }
        let textInsertionIndex = nonIntermediateContent.firstIndex(where: { $0.type == "text" }) ?? nonIntermediateContent.endIndex
        var nextContent = nonIntermediateContent
        nextContent.insert(contentsOf: normalizedMessages.map {
            MessageContentItem(type: "intermediate_text", text: $0, url: nil)
        }, at: textInsertionIndex)
        content = nextContent
    }

    mutating func upsertContentItem(_ item: MessageContentItem) {
        if let existingIndex = content.firstIndex(where: { Self.isSameSavedImage($0, item) }) {
            content[existingIndex] = Self.mergedSavedImage(existing: content[existingIndex], incoming: item)
            return
        }
        if item.type == "reasoning_text" {
            streamingReasoningText = ""
            removeEmptyTextPlaceholders()

            if let contentItemId = item.contentItemId,
               let existingIndex = content.firstIndex(where: { $0.type == "reasoning_text" && $0.contentItemId == contentItemId }) {
                content[existingIndex] = item
                return
            }

            content.append(item)
            return
        }

        if item.type == "tool_invocation" {
            removeEmptyTextPlaceholders()

            if let existingIndex = content.firstIndex(where: { Self.isSameToolInvocation($0, item) }) {
                content[existingIndex] = Self.mergedToolInvocation(existing: content[existingIndex], incoming: item)
                return
            }

            content.append(item)
            return
        }

        if item.type == "intermediate_text", let contentItemId = item.contentItemId,
           let existingIndex = content.firstIndex(where: { $0.type == "intermediate_text" && $0.contentItemId == contentItemId }) {
            content[existingIndex] = item
            return
        }

        if item.type == "text" {
            if let contentItemId = item.contentItemId,
               let existingIndex = content.firstIndex(where: { $0.type == "text" && $0.contentItemId == contentItemId }) {
                content[existingIndex] = item
                return
            }

            if let existingIndex = content.firstIndex(where: { $0.type == "text" && $0.contentItemId == nil }) {
                content[existingIndex] = item
                return
            }

            content.append(item)
            return
        }

        let insertionIndex = content.firstIndex(where: { $0.type == "text" }) ?? content.endIndex
        content.insert(item, at: insertionIndex)
    }

    mutating private func removeEmptyTextPlaceholders() {
        content.removeAll { item in
            item.type == "text" && (item.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
    }

    static func normalizedContentItems(_ items: [MessageContentItem]) -> [MessageContentItem] {
        items.reduce(into: []) { result, item in
            if let index = result.firstIndex(where: { isSameSavedImage($0, item) }) {
                result[index] = mergedSavedImage(existing: result[index], incoming: item)
                return
            }
            guard item.type == "tool_invocation",
                  let existingIndex = result.firstIndex(where: { Self.isSameToolInvocation($0, item) }) else {
                result.append(item)
                return
            }

            result[existingIndex] = Self.mergedToolInvocation(existing: result[existingIndex], incoming: item)
        }
    }

    private static func isSameSavedImage(_ left: MessageContentItem, _ right: MessageContentItem) -> Bool {
        guard left.type == "image", right.type == "image", let mediaId = left.mediaId,
              !mediaId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return mediaId == right.mediaId
    }

    private static func mergedSavedImage(existing: MessageContentItem, incoming: MessageContentItem) -> MessageContentItem {
        var merged = existing
        merged.url = incoming.url ?? existing.url
        merged.fileName = incoming.fileName ?? existing.fileName
        merged.mimeType = incoming.mimeType ?? existing.mimeType
        merged.fileSize = incoming.fileSize ?? existing.fileSize
        merged.urlExpiresAt = incoming.urlExpiresAt ?? existing.urlExpiresAt
        merged.contentItemId = existing.contentItemId ?? incoming.contentItemId
        return merged
    }

    static func isSameToolInvocation(_ left: MessageContentItem, _ right: MessageContentItem) -> Bool {
        guard left.type == "tool_invocation", right.type == "tool_invocation" else {
            return false
        }

        if let leftToolInvocationId = left.toolInvocationId,
           let rightToolInvocationId = right.toolInvocationId,
           !leftToolInvocationId.isEmpty, !rightToolInvocationId.isEmpty {
            return leftToolInvocationId == rightToolInvocationId
        }

        if let leftContentItemId = left.contentItemId,
           let rightContentItemId = right.contentItemId,
           !leftContentItemId.isEmpty,
           leftContentItemId == rightContentItemId {
            return true
        }

        return false
    }

    static func mergedToolInvocation(existing: MessageContentItem, incoming: MessageContentItem) -> MessageContentItem {
        if ["executing", "running"].contains(existing.status ?? ""), incoming.status == "cancelled" {
            return existing
        }
        if ["approved", "executing", "running"].contains(existing.status ?? ""),
           ["rejected", "denied"].contains(incoming.status ?? "") {
            return existing
        }
        if existing.hasTerminalToolStatus && incoming.status != existing.status {
            return existing
        }
        if toolStatusRank(incoming.status) < toolStatusRank(existing.status) {
            return existing
        }

        var merged = existing
        merged.text = incoming.text ?? existing.text
        merged.url = incoming.url ?? existing.url
        merged.mediaId = incoming.mediaId ?? existing.mediaId
        merged.fileName = incoming.fileName ?? existing.fileName
        merged.mimeType = incoming.mimeType ?? existing.mimeType
        merged.fileSize = incoming.fileSize ?? existing.fileSize
        merged.urlExpiresAt = incoming.urlExpiresAt ?? existing.urlExpiresAt
        merged.contentItemId = existing.contentItemId ?? incoming.contentItemId
        merged.toolInvocationId = existing.toolInvocationId ?? incoming.toolInvocationId
        merged.toolId = incoming.toolId ?? existing.toolId
        merged.functionName = incoming.functionName ?? existing.functionName
        merged.status = incoming.status ?? existing.status
        merged.displayArguments = incoming.displayArguments ?? existing.displayArguments
        merged.displayResult = incoming.displayResult ?? existing.displayResult
        merged.pendingApproval = merged.status == "requires_approval"
            ? incoming.pendingApproval ?? existing.pendingApproval : nil
        return merged
    }

    private static func toolStatusRank(_ status: String?) -> Int {
        switch status {
        case "started": return 1
        case "requires_approval": return 2
        case "approved": return 3
        case "executing", "running": return 4
        case "completed", "failed", "rejected", "denied", "cancelled": return 5
        default: return 0
        }
    }

    // Keep the first invocation's position, even when a continuation owns the update.
    @discardableResult
    static func reconcileToolInvocation(_ item: MessageContentItem, in messages: inout [ChatMessage], isRealtime: Bool, sessionId: String? = nil) -> Bool {
        // Answer state is keyed by message and invocation. Invocation IDs can recur in later replies.
        guard item.type == "tool_invocation", !item.isInteractiveAnswerTool else { return false }
        func matches(_ candidate: MessageContentItem) -> Bool {
            !candidate.isInteractiveAnswerTool && isSameToolInvocation(candidate, item)
        }
        guard let owner = messages.firstIndex(where: {
            !$0.isUser && $0.isRealtime == isRealtime
                && (sessionId == nil || $0.realtime?.source?.sessionId == sessionId)
                && $0.content.contains(where: matches)
        }) else { return false }
        let originalApprovalId = messages[owner].content.first(where: matches)?.pendingApproval?.approvalRequestId

        for index in messages.indices where index > owner && messages[index].isRealtime == isRealtime
            && !messages[index].isUser && (sessionId == nil || messages[index].realtime?.source?.sessionId == sessionId) {
            let duplicates = messages[index].content.filter(matches)
            for duplicate in duplicates { messages[owner].upsertContentItem(duplicate) }
            messages[index].content.removeAll(where: matches)
        }
        messages[owner].upsertContentItem(item)
        if let merged = messages[owner].content.first(where: matches),
           merged.status != "requires_approval",
           let approvalId = messages[owner].pendingApproval?.approvalRequestId,
           approvalId == (originalApprovalId ?? item.pendingApproval?.approvalRequestId) {
            messages[owner].pendingApproval = nil
        }
        return true
    }

    static func mergeCompletedContent(existingContent: [MessageContentItem], nextContent: [MessageContentItem]) -> [MessageContentItem] {
        guard !nextContent.isEmpty else { return normalizedContentItems(existingContent) }
        if !existingContent.contains(where: { $0.type == "tool_invocation" }) {
            let preservedTypes: Set<String> = ["reasoning_text", "intermediate_text"]
            let nextHasStructuredContent = nextContent.contains { preservedTypes.contains($0.type) || $0.type == "tool_invocation" }
            let prefix = nextHasStructuredContent ? [] : existingContent.filter { preservedTypes.contains($0.type) }
            return normalizedContentItems(prefix + nextContent)
        }
        var merged = ChatMessage(message: "", isUser: false, content: existingContent)
        for item in nextContent {
            if item.type != "tool_invocation", merged.content.contains(item) { continue }
            merged.upsertContentItem(item)
        }
        return merged.content
    }
}

struct RealtimeTimelineMetadata: Equatable, Sendable {
    var sessionId: String?
    var turnId: String?
    var entryId: String?
    var entryIndex: Int?
    var previousEntryId: String?
    var timelineItemId: String?
    var previousItemId: String?
    var contentItemId: String?
    var interactionId: String?
    var interactionUserItemId: String?
    var receivedSequence: Int?
    var displayMessageId: String?
    var displayMessageRole: String?

    var hasTimelineIdentity: Bool {
        entryId?.isEmpty == false || timelineItemId?.isEmpty == false
    }

    var messageRealtime: MessageRealtimeMetadata? {
        guard sessionId != nil || turnId != nil || entryId != nil || timelineItemId != nil || contentItemId != nil || interactionId != nil else {
            return nil
        }

        return MessageRealtimeMetadata(
            source: MessageRealtimeSource(
                sessionId: sessionId,
                turnId: turnId,
                entryId: entryId,
                timelineItemId: timelineItemId,
                contentItemId: contentItemId,
                interactionId: interactionId
            )
        )
    }
}

/// Original call audio takes precedence over synthesis, including when its clip is unavailable.
enum ChatMessageAudioSource: Equatable {
    case saved(String)
    case original(sessionId: String, entryId: String?)
    case speech
    case none
}

extension ChatMessage {
    var voiceSessionId: String? { voice?.sessionId ?? realtime?.source?.sessionId }

    var messageAudioSource: ChatMessageAudioSource {
        guard !isUser, voice?.kind != "task_result" else { return .none }
        if voiceSessionId != nil,
           let id = content.first(where: { $0.type == "audio" && $0.mediaId?.isEmpty == false })?.mediaId {
            return .saved(id)
        }
        if voice?.kind == "spoken", let sessionId = voiceSessionId {
            return .original(sessionId: sessionId, entryId: realtime?.source?.entryId)
        }
        return message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .none : .speech
    }
}
