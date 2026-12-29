import Foundation

/// Retained metadata for one run. Missing usage is unknown, and child usage is separate.
public struct RunInspection: Decodable, Sendable, Identifiable {
    public var id: String { runId }
    public let runId: String
    public let status: String
    public let createdAt: String
    public let completedAt: String?
    public let statusDetail: String?
    public let origin: String?
    public let model: String?
    public let admissionTraceId: String?
    public let context: Context
    public let usage: Usage
    public let timeline: [Event]
    public let gaps: [String]
    public let diagnostics: Diagnostics?
    public let tree: Tree?
    public let team: TeamInspection?
    public let feedback: RunFeedback?
    public let feedbackEnabled: Bool?
    public let versions: Versions?

    /// Opaque revision labels from admission. These never include the instruction or tool content.
    public struct Versions: Decodable, Sendable {
        public let instructions: String?
        public let tools: String?
        public let settings: String?
        public let agent: String?
        public let release: String?
    }

    public struct Context: Decodable, Sendable {
        public let historyMessages: Int?
        public let availableTools: Int?
        public let memoryClaims: Int?
        public let compactions: Int?
        public let contextCountingSkips: Int?
        public let scope: String?
    }

    public struct Usage: Decodable, Sendable {
        public let inputTokens: Int?
        public let outputTokens: Int?
        public let cachedInputTokens: Int?
        public let reasoningOutputTokens: Int?
        public let reportedCostMicroUnits: Int?
        public let estimatedCostMicroUnits: Int?
        public let reservations: Int?
        public let missingTokenReports: Int?
        public let unpriced: Int?
    }

    /// A future event can still be displayed with its time and kind.
    public struct Event: Decodable, Sendable {
        public let kind: String
        public let at: String
        public let state: String?
        public let name: String?
        public let status: String?
        public let decidedAt: String?
        public let runId: String?
        public let completedAt: String?
        public let usage: Usage?
        public let reservedCostMicroUnits: Int?
    }

    public struct Diagnostics: Decodable, Sendable {
        public let operations: [Operation]
        public let truncated: Bool
        public let context: [String: Int]?
        public let warnings: [String]
    }

    public struct Operation: Decodable, Sendable {
        public let kind: String
        public let at: String
        public let status: String
        public let name: String?
        public let provider: String?
        public let model: String?
        public let reason: String?
        public let durationMs: Double?
        public let inputTokens: Int?
        public let outputTokens: Int?
        public let httpStatus: Int?
        public let retries: Int?
        public let waitMs: Int?
    }

    public struct Tree: Decodable, Sendable {
        public let nodes: [Node]
        public let usage: Usage
        public let partial: Bool
    }

    public struct Node: Decodable, Sendable, Identifiable {
        public var id: String { runId }
        public let runId: String
        public let status: String
        public let createdAt: String
        public let parentRunId: String?
        public let model: String?
        public let completedAt: String?
        public let usage: Usage
    }
}

/// A newest-first page. Totals include each owned descendant once. Child usage is a subset.
public struct ConversationInspection: Decodable, Sendable {
    public let conversationId: String
    public let turns: [Turn]
    public let usage: RunInspection.Usage
    public let childUsage: RunInspection.Usage
    public let models: [ModelUsage]
    public let toolCalls: Int
    public let childRuns: Int
    public let modelSwitches: Int
    public let partial: Bool
    public let nextBefore: String?

    public struct Turn: Decodable, Sendable, Identifiable {
        public var id: String { runId }
        public let runId: String
        public let status: String
        public let createdAt: String
        public let completedAt: String?
        public let model: String?
        public let historyMessages: Int?
        public let inputContextTokens: Int?
        public let toolCalls: Int
        public let childRuns: Int
        public let usage: RunInspection.Usage
        public let versions: RunInspection.Versions?
        public let team: TeamTurnSummary?
    }

    public struct ModelUsage: Decodable, Sendable {
        public let model: String?
        public let usage: RunInspection.Usage
    }
}

public struct RunFeedback: Codable, Sendable, Equatable {
    public enum Rating: String, Codable, Sendable {
        case positive, negative
    }

    public enum Reason: String, Codable, Sendable, CaseIterable {
        case incorrect
        case wrongTool = "wrong_tool"
        case incomplete, slow, instructions, other
    }

    public let rating: Rating
    public let reason: Reason?

    /// The server accepts a reason only for negative feedback.
    public init(rating: Rating, reason: Reason? = nil) {
        self.rating = rating
        self.reason = rating == .negative ? reason : nil
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let rating = try values.decode(Rating.self, forKey: .rating)
        let reason = try values.decodeIfPresent(String.self, forKey: .reason)
        self.init(rating: rating, reason: reason.flatMap(Reason.init(rawValue:)))
    }
}

public struct RunExperienceConfiguration: Decodable, Sendable {
    public let sampleRate: Double
    public let inspectionEnabled: Bool
    public let conversationInspectionEnabled: Bool
    public let coverageEnabled: Bool

    private enum CodingKeys: String, CodingKey {
        case sampleRate, inspectionEnabled, conversationInspectionEnabled, coverageEnabled
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sampleRate = try values.decode(Double.self, forKey: .sampleRate)
        inspectionEnabled = try values.decode(Bool.self, forKey: .inspectionEnabled)
        conversationInspectionEnabled = try values.decodeIfPresent(Bool.self, forKey: .conversationInspectionEnabled) ?? false
        coverageEnabled = try values.decodeIfPresent(Bool.self, forKey: .coverageEnabled) ?? false
    }
}

/// Local intervals only. Does not carry user, message, run or trace identifiers.
public struct RunExperienceSample: Encodable, Sendable {
    public enum Stage: String, Encodable, Sendable {
        case firstText = "first_text"
        case firstActivity = "first_activity"
        case approvalVisible = "approval_visible"
        case approvalResume = "approval_resume"
        case caughtUp = "caught_up"
        case finalRender = "final_render"
        case voicePlayback = "voice_playback"
    }

    public let stage: Stage
    public let durationMs: Int

    public init?(stage: Stage, durationMs: Int) {
        guard (0...3_600_000).contains(durationMs) else { return nil }
        self.stage = stage
        self.durationMs = durationMs
    }
}

/// Counts for sampled intervals only. Received measurements are counted by the server.
public struct RunExperienceCoverage: Encodable, Sendable {
    public enum Outcome: String, Encodable, Sendable {
        case started, discarded, dropped
    }

    public let stage: RunExperienceSample.Stage
    public let outcome: Outcome
    public let count: Int

    public init?(stage: RunExperienceSample.Stage, outcome: Outcome, count: Int) {
        guard (1...1_000_000).contains(count) else { return nil }
        self.stage = stage
        self.outcome = outcome
        self.count = count
    }
}

/// Decode only the evaluation fields intended for sharing. Never export the raw inspector response.
public struct RunEvaluationSample: Codable, Sendable {
    public struct Tool: Codable, Sendable {
        public let tool: String
        public let status: String
    }

    public struct Team: Codable, Sendable {
        public struct TreeUsage: Codable, Sendable {
            public let partial: Bool
            public let inputTokens: Int?
            public let outputTokens: Int?
            public let reportedCostMicroUnits: Int?
        }

        public let status: String
        public let tasks: Int
        public let accepted: Int
        public let abandoned: Int
        public let attempts: Int
        public let retries: Int
        public let dependencies: Int
        public let messages: Int
        public let delivered: Int
        public let tree: TreeUsage
    }

    public let team: Team?
    public let version: Int
    public let status: String
    public let partial: Bool
    public let durationMs: Int?
    public let inputTokens: Int?
    public let outputTokens: Int?
    public let reportedCostMicroUnits: Int?
    public let compactions: Int?
    public let tools: [Tool]
    public let approvals: [String]
    public let children: [String]
}
