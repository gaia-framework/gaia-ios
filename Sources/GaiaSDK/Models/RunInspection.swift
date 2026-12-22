import Foundation

/// Retained metadata for one run. Missing usage is unknown, and child usage is separate.
public struct RunInspection: Decodable, Sendable, Identifiable {
    public var id: String { runId }
    public let runId, status, createdAt: String
    public let completedAt, statusDetail, origin, model, admissionTraceId: String?
    public let context: Context
    public let usage: Usage
    public let timeline: [Event]
    public let gaps: [String]
    public let diagnostics: Diagnostics?
    public let tree: Tree?
    public let feedback: RunFeedback?
    public let feedbackEnabled: Bool?

    public struct Context: Decodable, Sendable {
        public let historyMessages, availableTools, memoryClaims, compactions, contextCountingSkips: Int?
        public let scope: String?
    }

    public struct Usage: Decodable, Sendable {
        public let inputTokens, outputTokens, cachedInputTokens, reasoningOutputTokens: Int?
        public let reportedCostMicroUnits, estimatedCostMicroUnits: Int?
        public let reservations, missingTokenReports, unpriced: Int?
    }

    /// A future event can still be displayed with its time and kind.
    public struct Event: Decodable, Sendable {
        public let kind, at: String
        public let state, name, status, decidedAt, runId, completedAt: String?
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
        public let kind, at, status: String
        public let name, provider, model, reason: String?
        public let durationMs: Double?
        public let inputTokens, outputTokens, httpStatus, retries, waitMs: Int?
    }

    public struct Tree: Decodable, Sendable {
        public let nodes: [Node]
        public let usage: Usage
        public let partial: Bool
    }

    public struct Node: Decodable, Sendable, Identifiable {
        public var id: String { runId }
        public let runId, status, createdAt: String
        public let parentRunId, model, completedAt: String?
        public let usage: Usage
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

/// Decode only the evaluation fields intended for sharing. Never export the raw inspector response.
public struct RunEvaluationSample: Codable, Sendable {
    public struct Tool: Codable, Sendable {
        public let tool, status: String
    }

    public let version: Int
    public let status: String
    public let partial: Bool
    public let durationMs, inputTokens, outputTokens, reportedCostMicroUnits, compactions: Int?
    public let tools: [Tool]
    public let approvals, children: [String]
}
