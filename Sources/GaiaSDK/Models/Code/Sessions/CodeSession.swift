import Foundation

/// Versions are per session. A fetch returns a complete snapshot, including after a reconnect.
public struct CodeSession: Decodable, Identifiable, Sendable {
    public let id: String
    /// Only available to the Assistant account, never a paired device credential.
    public let origin: String?
    public let draftId: String?
    public let title: String
    public let repository: String
    public let branch: String
    public let host: String
    public let model: String
    public let reasoningEffort: String?
    public let permissions: Permissions?
    public let delegation: String?
    public let agentEdits: Bool?
    public let agentWorkspace: String?
    public let browserActivity: CodeBrowserActivity?

    public struct Permissions: Codable, Sendable, Equatable {
        public var debug: Bool
        public var autoApprove: Bool

        public init(debug: Bool = false, autoApprove: Bool = false) {
            self.debug = debug
            self.autoApprove = autoApprove
        }

        public var active: Bool { debug || autoApprove }
    }
    public let state: String
    public let checkConfigured: Bool?
    private let continuationAllowed: Bool?

    private enum CodingKeys: String, CodingKey {
        case id, origin, draftId, title, repository, branch
        case host, model, reasoningEffort, permissions, delegation, agentEdits
        case agentWorkspace, browserActivity, state, attentionReason, failure, version
        case updatedAt, message, review, comments, targetId, chatOnly
        case suggestedTargetId, accessMode, parentTaskId, baseBranch, destination, commitSha
        case commitRevision, pullRequest, pushed, github, githubActions, pullRequestReady
        case mergedSha, relatedTasks, routine, history, historyStart, historyTotal
        case checkpoints, interruptedBase, attempt, queuedPrompt, queuedAttachments, steerable
        case steering, queuedModel, queuedReasoningEffort, debugEvidence, question, approval
        case compaction
        case checkConfigured
        case continuationAllowed = "canContinue"
    }

    public let attentionReason: String?
    public let failure: Failure?
    public let version: Int
    public let updatedAt: String
    public let message: String?
    public let review: Review?
    public let comments: [Comment]?
    public let targetId: String?
    public let chatOnly: Bool?
    public let suggestedTargetId: String?
    public var isChat: Bool { chatOnly == true && targetId == "@chat" }
    public let accessMode: String?
    public let parentTaskId: String?
    public let baseBranch: String?
    public let destination: String?
    public let commitSha: String?
    public let commitRevision: String?
    public let pullRequest: String?
    public let pushed: String?
    public let github: Bool?
    public let githubActions: [String]?
    public let pullRequestReady: Bool?
    public let mergedSha: String?
    public private(set) var relatedTasks: [RelatedTask]?

    /// Discovery only. A related repository has its own session, privileges and review.
    public struct RelatedTask: Decodable, Identifiable, Sendable, Equatable {
        public let id: String
        public let targetId: String
        public let repository: String
        public let host: String
        public let branch: String
        public let version: Int
        public let state: String
        public let needsInput: Bool
        public let revision: String?
        public let changedFiles: Int?
        public let checks: [String]?
        public let truncated: Bool?
        public let pullRequest: String?
        public let pullRequestReady: Bool?
        public let mergedSha: String?

        public var githubPullRequestURL: URL? { CodeSession.pullRequestURL(pullRequest) }
    }

    /// Child status can change without advancing the parent version. Never
    /// replace the parent review or grants with a same-version receipt.
    public func updatingRelatedTasks(from detail: Self) -> Self {
        guard version == detail.version, id.utf8.elementsEqual(detail.id.utf8),
              targetId.map({ Data($0.utf8) }) == detail.targetId.map({ Data($0.utf8) }) else { return self }
        var session = self
        session.relatedTasks = detail.relatedTasks
        return session
    }

    public let routine: Routine?
    public struct Routine: Decodable, Sendable {
        public let id: String
        public let name: String
        public let kind: String
        public let revision: String
    }
    public let history: [Turn]?
    public let historyStart: Int?
    public let historyTotal: Int?

    /// Absolute offsets keep playback and follow-up reconciliation stable across pages.
    public var firstTurnIndex: Int { historyStart ?? 0 }
    public var turnCount: Int { historyTotal ?? (firstTurnIndex + (history?.count ?? 0)) }

    public struct HistoryPage: Decodable, Sendable {
        public let history: [Turn]
        public let historyStart: Int
        public let historyTotal: Int

        func validate(before: Int?, start: Int?) throws {
            guard historyStart >= 0, historyTotal >= historyStart,
                  history.count <= historyTotal - historyStart, history.count <= 40,
                  start == nil || start == historyStart,
                  before == nil || before == historyStart + history.count else {
                throw NetworkError.invalidResponse
            }
        }
    }

    public let checkpoints: [String]?
    public let interruptedBase: String?
    public let attempt: String?
    public let queuedPrompt: String?
    public let queuedAttachments: [CodeAttachment]?
    public let steerable: Bool?
    public let steering: [Guidance]?
    public let queuedModel: String?
    public let queuedReasoningEffort: String?
    public let debugEvidence: [CodeDebugEvidence]?
    public let question: Question?
    public let approval: ToolApproval?
    public let compaction: Compaction?

    public struct ToolApproval: Decodable, Sendable, Hashable, Identifiable {
        public struct Tool: Decodable, Sendable, Hashable {
            public let name: String
            public let summary: String
            public let detail: String?
        }

        public enum Decision: String, Encodable, Sendable {
            case approve, reject
        }

        public let id: String
        public let summary: String
        public let createdAt: String
        public let tools: [Tool]

        public var requestedAt: Date? { CodePairing.date(createdAt) }

        public var reviewable: Bool {
            func present(_ value: String) -> Bool {
                !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            return present(id) && present(summary) && !tools.isEmpty
                && tools.allSatisfy { present($0.name) && present($0.summary) }
        }
    }

    public struct Question: Decodable, Identifiable, Equatable, Sendable {
        public let id: String
        public let text: String
        public let options: [String]
        public let items: [Item]?

        /// A voice draft is provisional until the whole group is submitted.
        public struct Item: Decodable, Identifiable, Equatable, Sendable {
            public let id: String
            public let text: String
            public let options: [String]
            public let draft: String?
            public let skipped: Bool?
        }

        public var validGroup: Bool {
            guard let items, (2...5).contains(items.count), !id.isEmpty,
                  Set(items.map(\.id)).count == items.count else { return false }
            return items.allSatisfy {
                !$0.id.isEmpty && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !($0.draft != nil && $0.skipped == true)
            }
        }

        public enum Reply: Sendable {
            case answer(String)
            case skip
        }

        public static func accepts(_ answer: String) -> Bool {
            let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && trimmed.utf16.count <= 4000
        }
    }

    public struct Compaction: Decodable, Equatable, Sendable {
        public let state: String
        public let at: String
    }

    public static func acceptsTitle(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.utf16.count <= 120
            && trimmed.rangeOfCharacter(from: .newlines.union(.controlCharacters)) == nil
    }

    public struct Guidance: Decodable, Identifiable, Sendable {
        public let id: String
        public let prompt: String
        public let status: String
        public let at: String
    }

    /// A receipt can move to history if the next attempt starts before a retry.
    public func guidance(for requestId: UUID) -> Guidance? {
        if let match = steering?.first(where: { UUID(uuidString: $0.id) == requestId }) { return match }
        for turn in (history ?? []).reversed() {
            if let match = turn.steering?.first(where: { UUID(uuidString: $0.id) == requestId }) { return match }
        }
        return nil
    }

    public struct Turn: Decodable, Sendable {
        public let prompt: String?
        public let attachments: [CodeAttachment]?
        public let steering: [Guidance]?
        public let summary: String?
        public let model: String?
        public let reasoningEffort: String?
        public let clarifications: [Clarification]?
        public let activity: Activity?
    }

    /// Only public, server-supplied updates. Never infer reasoning or token totals from message text.
    public struct Activity: Decodable, Identifiable, Sendable {
        public struct Entry: Decodable, Sendable {
            public let kind: String
            public let text: String
            public let at: String
            public let id: String?
            public let operation: String?
            public let state: String?
            public let path: String?
            public let command: String?
            public let additions: Int?
            public let deletions: Int?
            public let hasDetail: Bool?

            public var timestamp: Date? { Activity.date(at) }

            public var detailID: UUID? {
                guard kind == "tool", hasDetail == true, let id else { return nil }
                return UUID(uuidString: id)
            }
        }

        public struct Detail: Decodable, Sendable {
            public let patch: String?
            public let output: String?
            public let truncated: Bool

            /// Read-only evidence from this individual operation, independent of the review revision.
            public var files: [CodePatch.File] {
                guard let patch, !patch.isEmpty else { return [] }
                return CodePatch(Review(revision: "", diff: patch, truncated: truncated, checks: [],
                                        base: nil, files: nil)).files
            }
        }

        /// The most recent model request in this turn. Run totals can cover many requests.
        public struct Context: Decodable, Sendable {
            public let inputTokens: Int
            public let windowTokens: Int
            public let reservedOutputTokens: Int
            public let usableTokens: Int
            public let accuracy: String
            public let at: String

            public var timestamp: Date? { Activity.date(at) }
            public var percentage: String? {
                guard inputTokens >= 0, inputTokens <= usableTokens, usableTokens > 0,
                      windowTokens >= usableTokens, reservedOutputTokens == windowTokens - usableTokens,
                      accuracy == "measured" || accuracy == "estimated"
                else { return nil }
                let percent = 100 * Double(inputTokens) / Double(usableTokens)
                if inputTokens > 0, percent < 1 { return accuracy == "estimated" ? "≈<1%" : "<1%" }
                let rounded = inputTokens < usableTokens ? min(99, percent.rounded()) : 100
                return (accuracy == "estimated" ? "≈" : "") + rounded.formatted() + "%"
            }
        }

        public let id: String
        public let startedAt: String
        public let finishedAt: String?
        public let status: String
        public let entries: [Entry]
        public let agents: [Agent]?
        public let omitted: Int?
        public let inputTokens: Int?
        public let outputTokens: Int?
        public let context: Context?

        /// A stale sample must never describe the reduced prompt after compaction.
        public var latestContext: Context? {
            guard let context, context.percentage != nil, let at = context.timestamp else { return nil }
            if let event = entries.last(where: { $0.kind == "compaction" }) {
                guard let reduced = Self.date(event.at), reduced <= at else { return nil }
            }
            return context
        }

        public var updates: [Entry] { entries.filter { $0.kind == "progress" || $0.kind == "tool" } }
        public var reasoning: [Entry] {
            entries.filter {
                $0.kind == "reasoning" && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
        public var compactions: [Entry] { entries.filter { $0.kind == "compaction" } }

        public var start: Date? { Self.date(startedAt) }
        public var finish: Date? { finishedAt.flatMap(Self.date) }

        static func date(_ source: String) -> Date? {
            (try? Date(source, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
                ?? (try? Date(source, strategy: .iso8601))
        }

        public func duration(now: Date) -> TimeInterval? {
            guard let start, let end = status == "running" ? now : finish else { return nil }
            return max(0, end.timeIntervalSince(start))
        }
    }

    public struct Clarification: Decodable, Sendable {
        public let question: String
        public let answer: String?
    }

    public struct Review: Decodable, Sendable {
        public let revision: String
        public let diff: String
        public let truncated: Bool
        public let checks: [Check]
        public let base: String?
        public let files: [ChangedFile]?
    }

    public struct ChangedFile: Decodable, Sendable {
        public let previous: String?
        public let path: String
        public let status: String
    }

    public struct Comment: Decodable, Sendable {
        public let body: String
        public let path: String?
        public let line: Int?
        public let revision: String
    }

    public struct Check: Decodable, Sendable {
        public let name: String
        public let status: String
        public let output: String?
    }

    public var canQueue: Bool {
        acceptsGuidance && queuedPrompt?.isEmpty != false
    }

    public var canSteer: Bool { steerable == true && acceptsGuidance && approval == nil }

    private var acceptsGuidance: Bool {
        version > 0 && state == "running" && routine == nil
            && attempt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    public var canStop: Bool { version > 0 && (state == "running" || state == "queued") }
    public var isActive: Bool { canStop || state == "stopping" }
    /// A personal acknowledgment never changes this operational signal.
    public var needsAttention: Bool { needsAttention(in: nil) }
    public var canContinue: Bool {
        continuationAllowed != false && version > 0 && ["review", "failed", "stopped"].contains(state)
    }

    /// A new activity event can advance the version while the confirmation
    /// is open. Keep the decision only for the same run and queued work.
    /// Older hosts without attempt identifiers require the exact version.
    public func permitsStopConfirmed(for previous: CodeSession) -> Bool {
        guard canStop, previous.canStop, version >= previous.version,
              id.utf8.elementsEqual(previous.id.utf8),
              targetId.map({ Data($0.utf8) }) == previous.targetId.map({ Data($0.utf8) }),
              attempt.map({ Data($0.utf8) }) == previous.attempt.map({ Data($0.utf8) }),
              queuedPrompt.map({ Data($0.utf8) }) == previous.queuedPrompt.map({ Data($0.utf8) }),
              queuedAttachments == previous.queuedAttachments,
              queuedModel.map({ Data($0.utf8) }) == previous.queuedModel.map({ Data($0.utf8) }),
              queuedReasoningEffort == previous.queuedReasoningEffort else { return false }

        return version == previous.version || attempt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    /// A direct stop receipt must identify the run the user confirmed.
    /// A later poll may instead report natural completion or a replacement run.
    public func acknowledgesStop(of request: CodeSession) -> Bool {
        request.canStop && version > request.version && (state == "stopping" || state == "stopped")
            && id.utf8.elementsEqual(request.id.utf8)
            && targetId.map({ Data($0.utf8) }) == request.targetId.map({ Data($0.utf8) })
            && attempt.map({ Data($0.utf8) }) == request.attempt.map({ Data($0.utf8) })
    }

    /// Apply only to a detail fetched for the same session and authority.
    public func supersedes(_ previous: CodeSession) -> Bool {
        id.utf8.elementsEqual(previous.id.utf8) && version > previous.version
    }
}
