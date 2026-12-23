import Foundation

public struct MessageWebSource: Codable, Equatable, Sendable {
    public enum ObservedKind: String, Codable, Sendable {
        case searchResult = "search_result"
        case extractedPage = "extracted_page"
    }

    public let sourceRef: String
    public let toolInvocationId: String
    public let url: String
    public let title: String?
    public let faviconUrl: String?
    public let observedKind: ObservedKind
    public let observedAt: String
    public let citedInAnswer: Bool

    private enum CodingKeys: String, CodingKey {
        case sourceRef, toolInvocationId, url, title, faviconUrl, observedKind, observedAt, citedInAnswer
    }

    public init(
        sourceRef: String, toolInvocationId: String, url: String, title: String?, faviconUrl: String? = nil,
        observedKind: ObservedKind, observedAt: String, citedInAnswer: Bool
    ) {
        self.sourceRef = sourceRef
        self.toolInvocationId = toolInvocationId
        self.url = url
        self.title = title
        self.faviconUrl = faviconUrl
        self.observedKind = observedKind
        self.observedAt = observedAt
        self.citedInAnswer = citedInAnswer
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sourceRef = try container.decode(String.self, forKey: .sourceRef)
        toolInvocationId = try container.decode(String.self, forKey: .toolInvocationId)
        url = try container.decode(String.self, forKey: .url)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        faviconUrl = try? container.decodeIfPresent(String.self, forKey: .faviconUrl)
        observedKind = try container.decode(ObservedKind.self, forKey: .observedKind)
        observedAt = try container.decode(String.self, forKey: .observedAt)
        citedInAnswer = try container.decode(Bool.self, forKey: .citedInAnswer)
    }

    public var safeURL: URL? {
        guard !url.unicodeScalars.contains(where: { $0.value <= 32 || $0.value == 127 }),
            let components = URLComponents(string: url),
            ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
            let host = components.host, !host.isEmpty,
            components.user == nil, components.password == nil
        else { return nil }

        return components.url
    }

    public var safeFaviconURL: URL? {
        SourceIconPolicy.safeURL(faviconUrl)
    }

    public var displayTitle: String {
        descriptiveTitle ?? safeURL?.host?.lowercased() ?? "Source"
    }

    fileprivate var pageURLKey: String? {
        guard let safeURL, var components = URLComponents(url: safeURL, resolvingAgainstBaseURL: false) else {
            return nil
        }

        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.fragment = nil
        if (components.scheme == "https" && components.port == 443)
            || (components.scheme == "http" && components.port == 80)
        {
            components.port = nil
        }
        if components.path.isEmpty { components.path = "/" }

        return components.url?.absoluteString
    }

    fileprivate var descriptiveTitle: String? {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty, trimmed.lowercased() != safeURL?.host?.lowercased(),
            trimmed != url, trimmed != safeURL?.absoluteString
        else { return nil }

        // A normalized spelling of this page's URL is still a placeholder title.
        let titleSource = MessageWebSource(
            sourceRef: sourceRef, toolInvocationId: toolInvocationId,
            url: trimmed, title: nil, observedKind: observedKind, observedAt: observedAt, citedInAnswer: citedInAnswer)
        if let titleKey = titleSource.pageURLKey, titleKey == pageURLKey { return nil }

        return trimmed
    }
}

/// Recorded icons are optional presentation hints, never a reason to infer another URL.
public enum SourceIconPolicy: Sendable {
    public static let maximumBytes = 256 * 1024

    public static func safeURL(_ value: String?) -> URL? {
        guard let value, !value.isEmpty, value.utf8.count <= 2048,
            !value.unicodeScalars.contains(where: { $0.value <= 32 || $0.value == 127 }),
            var components = URLComponents(string: value), components.scheme?.lowercased() == "https",
            components.user == nil, components.password == nil,
            components.port == nil || components.port == 443,
            let host = components.host?.lowercased(), host.count <= 253
        else { return nil }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let privateSuffixes = [
            "localhost", "local", "internal", "lan", "home", "test", "invalid", "example", "onion", "arpa",
        ]
        guard labels.count >= 2, let suffix = labels.last,
            !privateSuffixes.contains(String(suffix)), suffix.first?.isLetter == true,
            labels.allSatisfy({ label in
                !label.isEmpty && label.count <= 63 && label.first != "-" && label.last != "-"
                    && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
            })
        else { return nil }

        let sensitiveKey =
            #"(?:^(?:sig|key)$|token|secret|password|signature|credential|api[-_]?key|authorization|x-amz-|x-goog-)"#
        guard
            !(components.queryItems ?? []).contains(where: {
                $0.name.range(of: sensitiveKey, options: [.regularExpression, .caseInsensitive]) != nil
            })
        else { return nil }

        components.scheme = "https"
        components.host = host
        components.port = nil
        components.fragment = nil
        return components.url
    }

    public static func accepts(_ response: URLResponse) -> Bool {
        guard let response = response as? HTTPURLResponse,
            (200...299).contains(response.statusCode),
            response.expectedContentLength <= maximumBytes,
            let mime = response.mimeType?.lowercased()
        else { return false }

        return ["image/png", "image/jpeg", "image/gif", "image/webp", "image/x-icon", "image/vnd.microsoft.icon"]
            .contains(mime)
    }
}

public struct MessageWebSources: Codable, Equatable, Sendable {
    public let version: Int
    public let entries: [MessageWebSource]

    public var viewableEntries: [MessageWebSource] {
        guard version == 1 else { return [] }

        var pageOrder: [String] = []
        var pages: [String: [MessageWebSource]] = [:]

        for source in entries {
            guard let key = source.pageURLKey else { continue }
            if pages[key] == nil { pageOrder.append(key) }
            pages[key, default: []].append(source)
        }

        // Summaries are presentation copies; every original capture remains in entries.
        let summaries = pageOrder.compactMap { key -> MessageWebSource? in
            guard let group = pages[key], let first = group.first else { return nil }

            let opened = group.first { $0.observedKind == .extractedPage }
            let title =
                group.first { $0.observedKind == .extractedPage && $0.descriptiveTitle != nil }?.descriptiveTitle
                ?? group.first { $0.descriptiveTitle != nil }?.descriptiveTitle
            let icon =
                group.first { $0.observedKind == .extractedPage && $0.safeFaviconURL != nil }?.safeFaviconURL
                ?? group.first { $0.safeFaviconURL != nil }?.safeFaviconURL
            let representative = opened ?? first

            return MessageWebSource(
                sourceRef: representative.sourceRef, toolInvocationId: representative.toolInvocationId,
                url: representative.url, title: title, faviconUrl: icon?.absoluteString,
                observedKind: representative.observedKind,
                observedAt: representative.observedAt, citedInAnswer: group.contains { $0.citedInAnswer })
        }

        return summaries.filter(\.citedInAnswer) + summaries.filter { !$0.citedInAnswer }
    }

    public static func matchingSnapshot(
        incoming: MessageWebSources?, incomingMessageId: String?,
        retained: MessageWebSources?, retainedMessageId: String?
    ) -> MessageWebSources? {
        if let incomingMessageId, incomingMessageId != retainedMessageId {
            return incoming
        }

        return incoming ?? retained
    }

    public init(version: Int, entries: [MessageWebSource]) {
        self.version = version
        self.entries = entries
    }
}

public struct MessageVoiceMetadata: Codable, Equatable, Sendable {
    public let sessionId: String
    public let kind: String
    public let taskId: String?
    public let runId: String?
    public var contextRevision: Int? = nil

    public init(
        sessionId: String,
        kind: String,
        taskId: String?,
        runId: String?,
        contextRevision: Int? = nil
    ) {
        self.sessionId = sessionId
        self.kind = kind
        self.taskId = taskId
        self.runId = runId
        self.contextRevision = contextRevision
    }
}

public struct MessageContentItem: Codable, Equatable, Sendable {
    public var editSelection: SentImageSelection?
    public var type: String
    public var text: String?
    public var url: String?
    public var mediaId: String?
    public var fileName: String?
    public var mimeType: String?
    public var fileSize: Int?
    public var urlExpiresAt: String?
    public var contentItemId: String?
    public var toolInvocationId: String?
    public var toolId: String?
    public var functionName: String?
    public var status: String?
    public var displayArguments: JSONValue?
    public var displayResult: JSONValue?
    public var pendingApproval: PendingRunApproval?
    // Local canonical Run annotation, never part of the wire content.
    public var terminalRunStatus: RunStatus? = nil

    public var hasTerminalToolStatus: Bool {
        guard type == "tool_invocation" else {
            return false
        }

        return terminalRunStatus != nil || ["completed", "failed", "rejected", "denied", "cancelled"].contains(status)
    }

    public var hasPendingToolApproval: Bool {
        terminalRunStatus == nil && type == "tool_invocation" && status == "requires_approval"
            && pendingApproval?.status == .pending
    }

    public var toolStatusLabel: String {
        if let terminalRunStatus {
            if status == "requires_approval" { return "Approval no longer active" }
            if !["completed", "failed", "rejected", "denied", "cancelled"].contains(status) {
                return "Run \(terminalRunStatus.rawValue) · last tool status: \(status ?? "unknown")"
            }
        }
        switch status {
        case "started": return "Started"
        case "requires_approval": return "Needs approval"
        case "approved": return "Approved"
        case "executing", "running": return "Running"
        case "completed": return "Completed"
        case "cancelled": return "Cancelled"
        case "failed": return "Failed"
        case "rejected": return "Rejected"
        case "denied": return "Denied"
        case "pending": return "Pending"
        case "queued": return "Queued"
        default: return "Unknown"
        }
    }

    public init(runContentItem item: RunContentItem) {
        self.init(
            type: item.type, text: item.text, url: item.url, contentItemId: item.contentItemId,
            toolInvocationId: item.toolInvocationId, toolId: item.toolId, functionName: item.functionName,
            status: item.status, displayArguments: item.displayArguments, displayResult: item.displayResult,
            pendingApproval: item.pendingApproval, mediaId: item.mediaId, fileName: item.fileName,
            mimeType: item.mimeType, fileSize: item.fileSize, urlExpiresAt: item.urlExpiresAt)
    }

    enum CodingKeys: String, CodingKey {
        case type
        case text
        case url
        case contentItemId
        case toolInvocationId
        case toolId
        case functionName
        case status
        case displayArguments
        case displayResult
        case pendingApproval
        case bucket
        case key
        case blobKey
        case mimeType
        case mediaId, fileName, fileSize, urlExpiresAt, editSelection
    }

    public init(
        type: String,
        text: String?,
        url: String?,
        contentItemId: String? = nil,
        toolInvocationId: String? = nil,
        toolId: String? = nil,
        functionName: String? = nil,
        status: String? = nil,
        displayArguments: JSONValue? = nil,
        displayResult: JSONValue? = nil,
        pendingApproval: PendingRunApproval? = nil,
        mediaId: String? = nil, fileName: String? = nil, mimeType: String? = nil,
        fileSize: Int? = nil, urlExpiresAt: String? = nil
    ) {
        self.type = type
        self.text = text
        self.url = url
        self.mediaId = mediaId
        self.fileName = fileName
        self.mimeType = mimeType
        self.fileSize = fileSize
        self.urlExpiresAt = urlExpiresAt
        self.contentItemId = contentItemId
        self.toolInvocationId = toolInvocationId
        self.toolId = toolId
        self.functionName = functionName
        self.status = status
        self.displayArguments = displayArguments
        self.displayResult = displayResult
        self.pendingApproval = pendingApproval
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        text = try container.decodeIfPresent(String.self, forKey: .text)
        contentItemId = try container.decodeIfPresent(String.self, forKey: .contentItemId)
        toolInvocationId = try container.decodeIfPresent(String.self, forKey: .toolInvocationId)
        toolId = try container.decodeIfPresent(String.self, forKey: .toolId)
        functionName = try container.decodeIfPresent(String.self, forKey: .functionName)
        status = try container.decodeIfPresent(String.self, forKey: .status)
        displayArguments = try container.decodeIfPresent(JSONValue.self, forKey: .displayArguments)
        displayResult = try container.decodeIfPresent(JSONValue.self, forKey: .displayResult)
        pendingApproval = try container.decodeIfPresent(PendingRunApproval.self, forKey: .pendingApproval)
        mediaId = try container.decodeIfPresent(String.self, forKey: .mediaId)
        fileName = try container.decodeIfPresent(String.self, forKey: .fileName)
        mimeType = try container.decodeIfPresent(String.self, forKey: .mimeType)
        fileSize = try container.decodeIfPresent(Int.self, forKey: .fileSize)
        urlExpiresAt = try container.decodeIfPresent(String.self, forKey: .urlExpiresAt)
        editSelection = try container.decodeIfPresent(SentImageSelection.self, forKey: .editSelection)

        if let directURL = try container.decodeIfPresent(String.self, forKey: .url) {
            url = directURL
        } else if let bucket = try container.decodeIfPresent(String.self, forKey: .bucket),
            let key = try container.decodeIfPresent(String.self, forKey: .key)
        {
            url = "\(bucket)/\(key)"
        } else if let blobKey = try container.decodeIfPresent(String.self, forKey: .blobKey) {
            url = blobKey
        } else {
            url = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        try container.encodeIfPresent(text, forKey: .text)
        try container.encodeIfPresent(url, forKey: .url)
        try container.encodeIfPresent(contentItemId, forKey: .contentItemId)
        try container.encodeIfPresent(toolInvocationId, forKey: .toolInvocationId)
        try container.encodeIfPresent(toolId, forKey: .toolId)
        try container.encodeIfPresent(functionName, forKey: .functionName)
        try container.encodeIfPresent(status, forKey: .status)
        try container.encodeIfPresent(displayArguments, forKey: .displayArguments)
        try container.encodeIfPresent(displayResult, forKey: .displayResult)
        try container.encodeIfPresent(pendingApproval, forKey: .pendingApproval)
        try container.encodeIfPresent(mediaId, forKey: .mediaId)
        try container.encodeIfPresent(fileName, forKey: .fileName)
        try container.encodeIfPresent(mimeType, forKey: .mimeType)
        try container.encodeIfPresent(fileSize, forKey: .fileSize)
        try container.encodeIfPresent(urlExpiresAt, forKey: .urlExpiresAt)
        try container.encodeIfPresent(editSelection, forKey: .editSelection)
    }
}

public struct MessageRealtimeMetadata: Codable, Equatable, Sendable {
    public var source: MessageRealtimeSource?

    public init(source: MessageRealtimeSource? = nil) {
        self.source = source
    }
}

public struct MessageRealtimeSource: Codable, Equatable, Sendable {
    public var sessionId: String?
    public var turnId: String?
    public var entryId: String?
    public var timelineItemId: String?
    public var contentItemId: String?
    public var interactionId: String?

    public init(
        sessionId: String? = nil,
        turnId: String? = nil,
        entryId: String? = nil,
        timelineItemId: String? = nil,
        contentItemId: String? = nil,
        interactionId: String? = nil
    ) {
        self.sessionId = sessionId
        self.turnId = turnId
        self.entryId = entryId
        self.timelineItemId = timelineItemId
        self.contentItemId = contentItemId
        self.interactionId = interactionId
    }
}

public struct ImageData: Codable, Sendable {
    public var type: String
    public var path: String
    public var data: String?

    public init(type: String, path: String, data: String? = nil) {
        self.type = type
        self.path = path
        self.data = data
    }
}

public struct Message: Identifiable, Codable, Sendable {
    let hasStableIdentifier: Bool
    public var id: String
    public var sequence: Int?
    public var role: String
    public var name: String?
    public var content: [MessageContentItem]
    public var timestamp: String?
    public var images: [ImageData]?
    public var conversationId: String?
    public var source: String?
    public var realtime: MessageRealtimeMetadata?
    public var conversationSources: [ConversationSource]? = nil
    public var webSources: MessageWebSources?
    public var runId: String?
    public var voice: MessageVoiceMetadata?

    enum CodingKeys: String, CodingKey {
        case id
        case sequence
        case role
        case name
        case content
        case timestamp
        case images
        case conversationId
        case source
        case realtime
        case webSources, conversationSources
        case runId
        case voice
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        let stableID = try container.decodeIfPresent(String.self, forKey: .id)
        hasStableIdentifier = stableID?.isEmpty == false
        id = stableID ?? UUID().uuidString
        sequence = try Self.decodeFlexibleIntIfPresent(from: container, forKey: .sequence)
        role = try container.decode(String.self, forKey: .role)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        timestamp = try container.decodeIfPresent(String.self, forKey: .timestamp)
        images = try container.decodeIfPresent([ImageData].self, forKey: .images)
        conversationId = try container.decodeIfPresent(String.self, forKey: .conversationId)
        source = try container.decodeIfPresent(String.self, forKey: .source)
        realtime = try container.decodeIfPresent(MessageRealtimeMetadata.self, forKey: .realtime)
        conversationSources = try? container.decodeIfPresent([ConversationSource].self, forKey: .conversationSources)
        webSources = try? container.decodeIfPresent(MessageWebSources.self, forKey: .webSources)
        // Supplementary associations must not prevent otherwise valid message history from loading.
        runId = try? container.decode(String.self, forKey: .runId)
        voice = try? container.decode(MessageVoiceMetadata.self, forKey: .voice)

        if let rawContent = try? container.decode(String.self, forKey: .content) {
            content = rawContent.isEmpty ? [] : [MessageContentItem(type: "text", text: rawContent, url: nil)]
        } else if let structuredContent = try? container.decode([MessageContentItem].self, forKey: .content) {
            content = structuredContent
        } else if let singleContent = try? container.decode(MessageContentItem.self, forKey: .content) {
            content = [singleContent]
        } else {
            content = []
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(sequence, forKey: .sequence)
        try container.encode(role, forKey: .role)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encode(content, forKey: .content)
        try container.encodeIfPresent(timestamp, forKey: .timestamp)
        try container.encodeIfPresent(images, forKey: .images)
        try container.encodeIfPresent(conversationId, forKey: .conversationId)
        try container.encodeIfPresent(source, forKey: .source)
        try container.encodeIfPresent(realtime, forKey: .realtime)
        try container.encodeIfPresent(conversationSources, forKey: .conversationSources)
        try container.encodeIfPresent(webSources, forKey: .webSources)
        try container.encodeIfPresent(runId, forKey: .runId)
        try container.encodeIfPresent(voice, forKey: .voice)
    }

    private static func decodeFlexibleIntIfPresent(
        from container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) throws -> Int? {
        if !(container.contains(key)), true {
            return nil
        }

        if try container.decodeNil(forKey: key) {
            return nil
        }

        if let intValue = try? container.decode(Int.self, forKey: key) {
            return intValue
        }

        if let stringValue = try? container.decode(String.self, forKey: key) {
            return Int(stringValue)
        }

        return nil
    }
}
