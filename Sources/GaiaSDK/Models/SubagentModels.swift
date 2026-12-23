import Foundation

public struct DelegationSettings: Codable, Equatable, Sendable {
    public let enabled: Bool

    public let mode: String?
    public let teamId: String?

    public init(enabled: Bool, mode: String? = nil, teamId: String? = nil) {
        self.enabled = enabled
        self.mode = enabled ? mode : nil
        self.teamId = enabled && mode == "team" ? teamId : nil
    }

    public var usesTeam: Bool { enabled && mode == "team" }
}

/// Canonical owner-readable worker. Unknown lifecycle/status strings remain displayable.
public struct Subagent: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let parentRunId: String
    public let rootRunId: String
    public let conversationId: String
    public let state: String
    public let revision: Int
    public var name: String? = nil
    public var parentConversationId: String? = nil
    public var reports: [SubagentProgressReport]? = nil
    public var assistantId: String? = nil
    public var currentRunId: String? = nil
    public var latestRunId: String? = nil
    public var model: String? = nil
    public var instructions: String? = nil
    public var sharedContext: String? = nil
    public var assignment: String? = nil
    public var task: String? = nil
    public var currentRunStatus: String? = nil
    public var currentRunStatusDetail: String? = nil
    public var latestRunStatus: String? = nil
    public var latestRunStatusDetail: String? = nil
    public var latestUpdate: String? = nil
    public var lastActivityAt: String? = nil
    public var createdAt: String? = nil
    public var closedAt: String? = nil

    public static func validatedName(_ value: String) -> String? {
        // Match the backend's ECMAScript trim: NEL is a rejected control, while BOM is whitespace.
        let whitespace = CharacterSet(
            charactersIn:
                "\u{0009}\u{000A}\u{000B}\u{000C}\u{000D}\u{0020}\u{00A0}\u{1680}"
                + "\u{2000}\u{2001}\u{2002}\u{2003}\u{2004}\u{2005}\u{2006}\u{2007}"
                + "\u{2008}\u{2009}\u{200A}\u{2028}\u{2029}\u{202F}\u{205F}\u{3000}\u{FEFF}")
        let name = value.trimmingCharacters(in: whitespace)
        guard !name.isEmpty, name.utf16.count <= 80,
            !name.unicodeScalars.contains(where: {
                [.control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
            })
        else { return nil }
        return name
    }

    public init(
        id: String,
        parentRunId: String,
        rootRunId: String,
        conversationId: String,
        state: String,
        revision: Int,
        name: String? = nil,
        parentConversationId: String? = nil,
        reports: [SubagentProgressReport]? = nil,
        assistantId: String? = nil,
        currentRunId: String? = nil,
        latestRunId: String? = nil,
        model: String? = nil,
        instructions: String? = nil,
        sharedContext: String? = nil,
        assignment: String? = nil,
        task: String? = nil,
        currentRunStatus: String? = nil,
        currentRunStatusDetail: String? = nil,
        latestRunStatus: String? = nil,
        latestRunStatusDetail: String? = nil,
        latestUpdate: String? = nil,
        lastActivityAt: String? = nil,
        createdAt: String? = nil,
        closedAt: String? = nil
    ) {
        self.id = id
        self.parentRunId = parentRunId
        self.rootRunId = rootRunId
        self.conversationId = conversationId
        self.state = state
        self.revision = revision
        self.name = name
        self.parentConversationId = parentConversationId
        self.reports = reports
        self.assistantId = assistantId
        self.currentRunId = currentRunId
        self.latestRunId = latestRunId
        self.model = model
        self.instructions = instructions
        self.sharedContext = sharedContext
        self.assignment = assignment
        self.task = task
        self.currentRunStatus = currentRunStatus
        self.currentRunStatusDetail = currentRunStatusDetail
        self.latestRunStatus = latestRunStatus
        self.latestRunStatusDetail = latestRunStatusDetail
        self.latestUpdate = latestUpdate
        self.lastActivityAt = lastActivityAt
        self.createdAt = createdAt
        self.closedAt = closedAt
    }
}

public struct SpawnSubagentRequest: Encodable, Sendable {
    public let name: String
    public let task: String
    public var assistantId: String? = nil

    public init(name: String, task: String, assistantId: String? = nil) {
        self.name = name
        self.task = task
        self.assistantId = assistantId
    }
}
public struct SubagentRunRequest: Encodable, Sendable {
    public let content: [RunContentItem]
    public var parentRunId: String? = nil

    public init(content: [RunContentItem], parentRunId: String? = nil) {
        self.content = content
        self.parentRunId = parentRunId
    }
}

public struct SubagentProgressReport: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let subagentId: String
    public let childRunId: String
    public let parentRunId: String
    public let sequence: Int
    public let message: String
    public let createdAt: String

    public init(
        id: String,
        subagentId: String,
        childRunId: String,
        parentRunId: String,
        sequence: Int,
        message: String,
        createdAt: String
    ) {
        self.id = id
        self.subagentId = subagentId
        self.childRunId = childRunId
        self.parentRunId = parentRunId
        self.sequence = sequence
        self.message = message
        self.createdAt = createdAt
    }
}
public struct SubagentPage: Decodable, Sendable {
    public let subagents: [Subagent]
    public let nextCursor: String?

    public let team: AgentTeamSummary?
    public let teamMode: Bool?

    public init(subagents: [Subagent], nextCursor: String?, team: AgentTeamSummary? = nil, teamMode: Bool? = nil) {
        self.team = team
        self.teamMode = teamMode
        self.subagents = subagents
        self.nextCursor = nextCursor
    }
}
public struct SubagentRunPage: Decodable, Sendable {
    public let runs: [RunDTO]
    public let nextCursor: String?

    public init(runs: [RunDTO], nextCursor: String?) {
        self.runs = runs
        self.nextCursor = nextCursor
    }
}

extension Subagent {
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        parentRunId = try values.decode(String.self, forKey: .parentRunId)
        rootRunId = try values.decode(String.self, forKey: .rootRunId)
        conversationId = try values.decode(String.self, forKey: .conversationId)
        state = try values.decode(String.self, forKey: .state)
        revision = try values.decode(Int.self, forKey: .revision)
        name = try values.decodeIfPresent(String.self, forKey: .name)
        parentConversationId = try values.decodeIfPresent(String.self, forKey: .parentConversationId)
        reports = try values.decodeIfPresent([SubagentProgressReport].self, forKey: .reports)
        assistantId = try values.decodeIfPresent(String.self, forKey: .assistantId)
        currentRunId = try values.decodeIfPresent(String.self, forKey: .currentRunId)
        latestRunId = try values.decodeIfPresent(String.self, forKey: .latestRunId)
        model = try values.decodeIfPresent(String.self, forKey: .model)
        instructions = try values.decodeIfPresent(String.self, forKey: .instructions)
        sharedContext = try values.decodeIfPresent(String.self, forKey: .sharedContext)
        assignment = try values.decodeIfPresent(String.self, forKey: .assignment)
        task = try values.decodeIfPresent(String.self, forKey: .task)
        currentRunStatus = try values.decodeIfPresent(String.self, forKey: .currentRunStatus)
        currentRunStatusDetail = try values.decodeIfPresent(String.self, forKey: .currentRunStatusDetail)
        latestRunStatus = try values.decodeIfPresent(String.self, forKey: .latestRunStatus)
        latestRunStatusDetail = try values.decodeIfPresent(String.self, forKey: .latestRunStatusDetail)
        latestUpdate = try values.decodeIfPresent(String.self, forKey: .latestUpdate)
        createdAt = try values.decodeIfPresent(String.self, forKey: .createdAt)
        closedAt = try values.decodeIfPresent(String.self, forKey: .closedAt)
        // Live SQLite recovery projections may expose this timestamp as epoch milliseconds.
        // Normalize only display metadata; required worker and approval identities stay strict.
        if !values.contains(.lastActivityAt) {
            lastActivityAt = nil
        } else if try values.decodeNil(forKey: .lastActivityAt) {
            lastActivityAt = nil
        } else if let timestamp = try? values.decode(String.self, forKey: .lastActivityAt) {
            lastActivityAt = timestamp
        } else {
            let milliseconds = try values.decode(Double.self, forKey: .lastActivityAt)
            guard milliseconds.isFinite, abs(milliseconds) <= 253_402_300_799_999 else {
                throw DecodingError.dataCorruptedError(
                    forKey: .lastActivityAt, in: values,
                    debugDescription: "Activity timestamp is outside the supported date range.")
            }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            lastActivityAt = formatter.string(from: Date(timeIntervalSince1970: milliseconds / 1_000))
        }
    }
}
