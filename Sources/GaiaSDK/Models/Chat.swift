import Foundation

public enum WorkUpdates: String, Codable, Sendable {
    case inherit
    case onRequest = "on_request"
}

public struct Chat: Identifiable, Codable, Sendable {
    public var id: String
    public let title: String
    public let model: String
    public let createdAt: String?
    public let lastActivityAt: String?
    public let lastActivityType: String?
    public let summaryVersion: Int?
    public let lastReadMessageSequence: Int?
    public let latestMessageSequence: Int?
    public let hasUnread: Bool?
    public private(set) var pinRevision: Int?
    public private(set) var pinnedAt: String?
    public private(set) var messagePagingSupported: Bool?
    public private(set) var userId: String?
    public private(set) var instructions: String?
    public private(set) var includesInstructions: Bool
    // Instruction details may be older than the latest metadata-only summary.
    public private(set) var instructionsVersion: Int?
    public let assistantId: String?
    public let projectId: String?
    public let source: String?
    public let sourceConversationId: String?
    public let tools: [ToolReference]?
    public let fresh: Bool?
    /// Omitted on deployments that predate per-chat work updates.
    public let workUpdates: WorkUpdates?
    public var allowsWorkOffers: Bool { fresh == false && workUpdates != .onRequest }
    public let delegation: DelegationSettings?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case model
        case createdAt
        case lastActivityAt
        case lastActivityType
        case summaryVersion
        case lastReadMessageSequence
        case latestMessageSequence
        case hasUnread, pinRevision, pinnedAt, messagePagingSupported
        case userId
        case instructions
        case assistantId
        case projectId
        case source
        case sourceConversationId
        case tools
        case fresh
        case workUpdates
        case delegation
        case timestamp
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.model = try container.decode(String.self, forKey: .model)
        self.createdAt =
            try container.decodeIfPresent(String.self, forKey: .createdAt)
            ?? container.decodeIfPresent(String.self, forKey: .timestamp)
        self.lastActivityAt =
            try container.decodeIfPresent(String.self, forKey: .lastActivityAt)
            ?? container.decodeIfPresent(String.self, forKey: .timestamp)
        self.lastActivityType = try container.decodeIfPresent(String.self, forKey: .lastActivityType)
        self.summaryVersion = try Self.decodeFlexibleIntIfPresent(from: container, forKey: .summaryVersion)
        self.lastReadMessageSequence = try Self.decodeFlexibleIntIfPresent(
            from: container, forKey: .lastReadMessageSequence)
        self.latestMessageSequence = try Self.decodeFlexibleIntIfPresent(
            from: container, forKey: .latestMessageSequence)
        self.hasUnread = try container.decodeIfPresent(Bool.self, forKey: .hasUnread)
        pinRevision = try Self.decodeFlexibleIntIfPresent(from: container, forKey: .pinRevision)
        pinnedAt = try container.decodeIfPresent(String.self, forKey: .pinnedAt)
        messagePagingSupported = try container.decodeIfPresent(Bool.self, forKey: .messagePagingSupported)
        self.userId = try container.decodeIfPresent(String.self, forKey: .userId)
        self.includesInstructions = container.contains(.instructions)
        self.instructions = try container.decodeIfPresent(String.self, forKey: .instructions)
        self.instructionsVersion = includesInstructions ? summaryVersion : nil
        self.assistantId = try container.decodeIfPresent(String.self, forKey: .assistantId)
        self.projectId = try container.decodeIfPresent(String.self, forKey: .projectId)
        self.source = try container.decodeIfPresent(String.self, forKey: .source)
        self.sourceConversationId = try container.decodeIfPresent(String.self, forKey: .sourceConversationId)
        self.tools = try container.decodeIfPresent([ToolReference].self, forKey: .tools)
        self.workUpdates = try container.decodeIfPresent(WorkUpdates.self, forKey: .workUpdates)
        self.fresh = try container.decodeIfPresent(Bool.self, forKey: .fresh)
        self.delegation = try container.decodeIfPresent(DelegationSettings.self, forKey: .delegation)
    }

    public init(
        id: String,
        title: String,
        model: String,
        createdAt: String? = nil,
        lastActivityAt: String? = nil,
        lastActivityType: String? = nil,
        summaryVersion: Int? = nil,
        lastReadMessageSequence: Int? = nil,
        latestMessageSequence: Int? = nil,
        hasUnread: Bool? = nil,
        pinRevision: Int? = nil,
        pinnedAt: String? = nil,
        messagePagingSupported: Bool? = nil,
        userId: String? = nil,
        instructions: String? = nil,
        includesInstructions: Bool = true,
        instructionsVersion: Int? = nil,
        assistantId: String? = nil,
        projectId: String? = nil,
        source: String? = nil,
        sourceConversationId: String? = nil,
        tools: [ToolReference]? = nil,
        fresh: Bool? = nil,
        workUpdates: WorkUpdates? = nil,
        delegation: DelegationSettings? = nil
    ) {
        self.id = id
        self.title = title
        self.model = model
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
        self.lastActivityType = lastActivityType
        self.summaryVersion = summaryVersion
        self.lastReadMessageSequence = lastReadMessageSequence
        self.latestMessageSequence = latestMessageSequence
        self.hasUnread = hasUnread
        self.pinRevision = pinRevision
        self.pinnedAt = pinnedAt
        self.messagePagingSupported = messagePagingSupported
        self.userId = userId
        self.includesInstructions = includesInstructions
        self.instructions = instructions
        self.instructionsVersion = includesInstructions ? instructionsVersion ?? summaryVersion : nil
        self.assistantId = assistantId
        self.projectId = projectId
        self.source = source
        self.sourceConversationId = sourceConversationId
        self.tools = tools
        self.fresh = fresh
        self.workUpdates = workUpdates
        self.delegation = delegation
    }

    public func preservingOmittedInstructions(from current: Chat?) -> Chat {
        guard !includesInstructions, let current, current.id == id else { return self }
        var result = self
        result.instructions = current.instructions
        result.includesInstructions = current.includesInstructions
        result.instructionsVersion = current.instructionsVersion
        return result
    }

    public func mergingHydratedInstructions(from detail: Chat) -> Chat {
        guard id == detail.id, detail.includesInstructions else { return self }
        let hasNewerInstructions: Bool
        if let currentVersion = instructionsVersion, let incomingVersion = detail.instructionsVersion {
            hasNewerInstructions = incomingVersion > currentVersion
        } else {
            hasNewerInstructions = false
        }
        guard !includesInstructions || hasNewerInstructions else { return self }
        var result = self
        result.instructions = detail.instructions
        result.includesInstructions = true
        result.instructionsVersion = detail.instructionsVersion
        return result
    }

    public var isPinned: Bool { pinRevision != nil && pinnedAt != nil }

    /// A delayed mutation receipt only confirms the pin. The current summary
    /// owns every other field, including Fresh and any capability rollback.
    public func mergingPinReceipt(_ receipt: Chat) -> Chat {
        guard receipt.id == id, let userId, receipt.userId == userId,
              let pinRevision, let incoming = receipt.pinRevision, incoming > pinRevision
        else { return self }
        var result = self
        result.pinRevision = incoming
        result.pinnedAt = receipt.pinnedAt
        return result
    }

    /// Older events may omit capabilities entirely. A full list or a paging
    /// flag without a pin revision means the server has disabled pinning.
    public func reconcilingCapabilities(with current: Chat?, fullList: Bool = false) -> Chat {
        guard let current, current.id == id else { return self }
        if let userId, let owner = current.userId, userId != owner { return self }
        var result = self
        if !fullList && userId == nil { result.userId = current.userId }
        let preserveOmitted = !fullList && messagePagingSupported == nil
        if let currentRevision = current.pinRevision,
           pinRevision.map({ $0 < currentRevision }) ?? preserveOmitted {
            result.pinRevision = currentRevision
            result.pinnedAt = current.pinnedAt
        }
        if preserveOmitted {
            result.messagePagingSupported = current.messagePagingSupported
        }
        return result
    }

    public var activityDate: Date? {
        Self.dateFormatter.date(from: lastActivityAt ?? createdAt ?? "")
    }

    public var createdDate: Date? {
        Self.dateFormatter.date(from: createdAt ?? "")
    }

    private static let dateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(model, forKey: .model)
        try container.encodeIfPresent(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(lastActivityAt, forKey: .lastActivityAt)
        try container.encodeIfPresent(lastActivityType, forKey: .lastActivityType)
        try container.encodeIfPresent(summaryVersion, forKey: .summaryVersion)
        try container.encodeIfPresent(lastReadMessageSequence, forKey: .lastReadMessageSequence)
        try container.encodeIfPresent(latestMessageSequence, forKey: .latestMessageSequence)
        try container.encodeIfPresent(hasUnread, forKey: .hasUnread)
        if let pinRevision {
            try container.encode(pinRevision, forKey: .pinRevision)
            try container.encode(pinnedAt, forKey: .pinnedAt)
        }
        try container.encodeIfPresent(messagePagingSupported, forKey: .messagePagingSupported)
        try container.encodeIfPresent(userId, forKey: .userId)
        if includesInstructions { try container.encode(instructions, forKey: .instructions) }
        try container.encodeIfPresent(assistantId, forKey: .assistantId)
        try container.encodeIfPresent(projectId, forKey: .projectId)
        try container.encodeIfPresent(source, forKey: .source)
        try container.encodeIfPresent(sourceConversationId, forKey: .sourceConversationId)
        try container.encodeIfPresent(tools, forKey: .tools)
        try container.encodeIfPresent(fresh, forKey: .fresh)
        try container.encodeIfPresent(workUpdates, forKey: .workUpdates)
        try container.encodeIfPresent(delegation, forKey: .delegation)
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
