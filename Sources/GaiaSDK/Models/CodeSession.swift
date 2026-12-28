import Foundation

public struct CodeCapabilities: Decodable, Sendable {
    public struct Target: Decodable, Identifiable, Sendable {
        public let id: String
        public let name: String
        public let branch: String
        public let host: String
        public let shell: Bool?
        public let agentDebug: Bool?
        public let autoApproveTools: [String]?
        public let interactive: Bool?
        public let local: Bool?
    }

    public let enabled: Bool
    public let version: Int
    public let canCreate: Bool
    public let canReview: Bool
    public let targets: [Target]
    public let canPair: Bool?
    /// Opaque comparison value for paired clients. Never use this as a credential.
    public let draftScope: String?
    public let interactive: Bool?
    public let actions: [String]?
    public let reviewScopes: Bool?
    public let projects: Bool?
    public let renameSessions: Bool?
    public let questions: Bool?
    public let groupedQuestions: Bool?
    public let toolApprovals: Bool?
    public let sessionPermissions: Bool?
    public let linkedChecks: Bool?
    public let checkBatches: Bool?
    public let ranges: Bool?
    public let mergePreview: Bool?
    public let rebase: Bool?
    public let extensions: [CodeExtension]?
    public let archive: Bool?
    public let sideChat: Bool?
    public let model: String?
    public let models: [String]?
    public let mediaInputs: [String: [String]]?
    public let delegationModes: [String]?
    public let agentEdits: Bool?
    public let localAgentEdits: Bool?
    public let sharedAgentEdits: Bool?
    public let browserSessions: Bool?
    public let reasoningEfforts: [String: [String]]?
    public let turnModels: Bool?
    public let steering: Bool?
    public let worktreeStatus: Bool?
    public let ci: Bool?
    public let routines: Bool?
    public let workflows: Bool?

    public var supportsWorkflows: Bool { supportsRoutines && workflows == true }

    public var supportsRoutines: Bool { available && canCreate && routines == true }

    public func supportsHostedChecks(_ task: CodeSession) -> Bool {
        available && canReview && ci == true && task.github == true && task.pushed?.isEmpty == false
    }

    public func verifiesWorktree(_ session: CodeSession) -> Bool {
        worktreeStatus == true && session.state == "review" && canReview && session.review != nil
            && targets.contains { $0.id == session.targetId && $0.local == true }
    }

    public var selectableTurnModels: [String] {
        guard available, canCreate, turnModels == true else { return [] }
        let choices = selectableModels
        return choices.count > 1 ? choices : []
    }

    public var selectableModels: [String] {
        var seen = Set<String>()
        return (models ?? []).filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && seen.insert($0).inserted
        }
    }

    public var available: Bool { enabled && version == 1 && (canCreate || canReview) }

    public func allows(_ action: CodeAction, for session: CodeSession) -> Bool {
        guard available, canReview, session.version > 0, actions?.contains(action.rawValue) == true else {
            return false
        }
        if action.requiresPairing {
            guard interactive == true, session.state == "blocked" else { return false }
            if action == .snapshot { return session.review == nil && session.interruptedBase?.isEmpty == false }
            return session.review?.revision.isEmpty == false
        }
        guard session.state == "review", session.review?.revision.isEmpty == false else { return false }
        switch action {
        case .push, .draft, .commit:
            guard let review = session.review, review.hasVerifiedChanges,
                  session.queuedPrompt?.isEmpty != false else { return false }
            if action == .commit {
                return !review.diff.isEmpty && review.files?.isEmpty != true && session.commitRevision != review.revision
            }
            guard let sha = session.commitSha, !sha.isEmpty,
                  session.destination?.isEmpty == false, session.commitRevision == review.revision else { return false }
            // The action catalog spans all granted targets. A local publish
            // grant must never imply GitHub publication for another target.
            if session.github == true && interactive == true { return false }
            if action == .push { return session.pushed != sha }
            return session.github == true && session.pushed == sha && session.pullRequest == nil
        case .rerun, .comment: return true
        case .snapshot, .recover: return false
        }
    }

    /// A follow-up uses the task grant, independently of interactive shell access.
    public func allowsQueue(_ session: CodeSession) -> Bool {
        session.canQueue && allowsTaskWrite(session)
    }

    public func allowsSteer(_ session: CodeSession) -> Bool {
        steering == true && session.canSteer && allowsTaskWrite(session)
    }

    private func allowsTaskWrite(_ session: CodeSession) -> Bool {
        guard available, canCreate else { return false }
        guard let target = session.targetId else { return targets.isEmpty }
        return !target.isEmpty && targets.contains { $0.id.utf8.elementsEqual(target.utf8) }
    }

    public func allowsEditing(_ session: CodeSession) -> Bool {
        guard available, interactive == true, session.version > 0, session.state == "review" else { return false }
        // Legacy single-workspace catalogs did not return target IDs.
        guard let id = session.targetId else { return targets.isEmpty }
        let matches = targets.filter { $0.id == id }
        return !id.isEmpty && matches.count == 1 && matches[0].interactive != false
    }

    /// Device-backed checkouts only accept the approved test command via rerun.
    /// Unknown targets must never fall back to the single-command endpoint.
    public func allowsCommand(_ session: CodeSession) -> Bool {
        guard allowsEditing(session), let target = targets.first(where: { $0.id == session.targetId })
        else { return false }
        return target.local != true
    }

    public func allowsAgentDebug(targetId: String?, task: CodeSession? = nil) -> Bool {
        guard available, canCreate, let targetId, !targetId.isEmpty,
            targets.contains(where: { $0.id == targetId && $0.agentDebug == true })
        else { return false }
        guard let task else { return true }
        return task.targetId == targetId && task.canContinue && task.queuedPrompt?.isEmpty != false
    }

    public func approvalTools(for targetId: String?) -> [String] {
        guard available, canCreate, sessionPermissions == true, let targetId, !targetId.isEmpty else { return [] }
        let matches = targets.filter { $0.id.utf8.elementsEqual(targetId.utf8) }
        guard matches.count == 1, let names = matches[0].autoApproveTools else { return [] }
        var seen = Set<String>()
        return names.filter { !$0.isEmpty && $0.allSatisfy { !$0.isWhitespace } && seen.insert($0).inserted }
    }

    public func allowsShell(_ session: CodeSession) -> Bool {
        // Local agents can supply a copy to an approved sandbox. The grant
        // never enables arbitrary commands on the originating machine.
        allowsEditing(session) && targets.contains { target in
            target.id == session.targetId && target.shell == true
                && (target.local != true || target.interactive == true)
        }
    }
}

/// The output replaces the prior buffer. Only use the latest sequence when sending input.
public struct CodeShell: Decodable, Sendable {
    public let id: String
    public let revision: String
    public let output: String
    public let sequence: Int
    public let dap: Bool?
    public let debugOnly: Bool?
    public let idleTimeoutSeconds: Int?
    public let adapters: [CodeDebugger.Adapter]?
    public let debug: CodeDebugger?

    public static func accepts(_ line: String) -> Bool {
        line.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }
}

/// Versions are per session. A fetch returns a complete snapshot, including after a reconnect.
public struct CodeSession: Decodable, Identifiable, Sendable {
    public let id: String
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
    public let version: Int
    public let updatedAt: String
    public let message: String?
    public let review: Review?
    public let comments: [Comment]?
    public let targetId: String?
    public let destination: String?
    public let commitSha: String?
    public let commitRevision: String?
    public let pullRequest: String?
    public let pushed: String?
    public let github: Bool?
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
    public var canContinue: Bool { version > 0 && ["review", "failed", "stopped"].contains(state) }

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
        id == previous.id && version > previous.version
    }
}

public enum CodeAction: String, Sendable, Encodable, Identifiable, CaseIterable {
    case comment, rerun, commit, push, draft, snapshot, recover
    public var requiresPairing: Bool { self == .snapshot || self == .recover }
    public func accepts(body: String?) -> Bool {
        switch self {
        case .comment, .commit, .draft:
            guard let body, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            if self == .draft {
                return body.utf16.count <= 200 && body.rangeOfCharacter(from: .newlines) == nil
            }
            return body.utf16.count <= (self == .comment ? 4000 : 500)
        case .push, .rerun, .snapshot, .recover:
            return body == nil
        }
    }

    public func revision(for session: CodeSession) -> String? {
        self == .snapshot ? session.interruptedBase : session.review?.revision
    }
    public var id: String { rawValue }
}

public struct CodePairing: Decodable, Sendable {
    public let code: String
    public let expiresAt: String
    public var expiration: Date? { Self.date(expiresAt) }

    static func date(_ source: String) -> Date? {
        let precise = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return (try? precise.parse(source)) ?? (try? Date.ISO8601FormatStyle().parse(source))
    }
}

public struct CodeFile: Decodable, Sendable {
    public let path: String
    public let revision: String
    public let content: String
}

public struct CodeCommandResult: Decodable, Sendable {
    public let output: String
    public let exitCode: Int
    public let session: CodeSession
}
