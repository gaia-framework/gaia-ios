import GaiaSDK
import Foundation

extension RunDTO {
    var isActive: Bool { status == .queued || status == .running }
}

struct RunStatusContext {
    var cancellingRunId: String?
    var approvalRunId: String?
    var reconnectingRunId: String?
    var settledRunStatuses: [String: RunStatus] = [:]

    func isSettled(_ runId: String) -> Bool { settledRunStatuses[runId] != nil }
}

enum RunStatusPresentation {
    static func status(for run: RunDTO, context: RunStatusContext) -> RunStatus {
        run.isActive ? context.settledRunStatuses[run.id] ?? run.status : run.status
    }

    static func label(for run: RunDTO, context: RunStatusContext = .init()) -> String {
        switch status(for: run, context: context) {
        case .completed: return "Completed"
        case .failed: return "Failed"
        case .cancelled: return "Cancelled"
        case .queued, .running: break
        }
        if context.cancellingRunId == run.id || run.statusDetail == "cancelling" { return "Cancelling" }
        if context.approvalRunId == run.id || run.statusDetail == "waiting_for_approval" { return "Waiting for approval" }
        switch run.statusDetail {
        case "waiting_for_workspace": return "Preparing workspace"
        case "waiting_for_voice_context": return "Waiting for your response"
        case "waiting_for_recovery": return "Paused for recovery"
        case "waiting_for_budget": return "Paused for budget"
        default: break
        }
        if context.reconnectingRunId == run.id { return "Reconnecting" }
        return run.status == .queued ? "Queued" : "Running"
    }

    static func timestamp(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    /// Only persisted Run timestamps define the interval, including queue and approval waits.
    static func elapsedSeconds(for run: RunDTO, now: Date, context: RunStatusContext = .init()) -> Int? {
        guard let start = timestamp(run.createdAt),
              let end = run.isActive && !context.isSettled(run.id) ? now : timestamp(run.completedAt) else { return nil }
        let seconds = end.timeIntervalSince(start)
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return nil }
        return Int(seconds.rounded(.down))
    }

    static func duration(for run: RunDTO, now: Date, context: RunStatusContext = .init()) -> String {
        guard let seconds = elapsedSeconds(for: run, now: now, context: context) else { return "Duration unavailable" }
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m \(String(format: "%02d", seconds % 60))s" }
        return "\(seconds / 3600)h \(String(format: "%02d", seconds / 60 % 60))m"
    }
}

/// Shared with ChatRow so a hidden tool/reasoning segment cannot claim the Run's row.
enum ChatContentVisibility {
    static func generationProgress(_ item: MessageContentItem) -> String? {
        guard item.type == "tool_invocation", !item.hasTerminalToolStatus,
              ["running", "executing", "started", "queued", "approved"].contains(item.status) else { return nil }
        switch item.functionName {
        case "generate_image": return "Generating image…"
        case "edit_image": return "Editing image…"
        case "layerize_image": return "Preparing editable layers…"
        case "generate_video": return "Generating video…"
        case "generate_music": return "Generating music…"
        default: return nil
        }
    }
    static func collapsesVoiceTaskResult(_ message: ChatMessage, enabled: Bool) -> Bool {
        enabled && message.voice?.kind == "task_result"
            && !message.isPending && !message.isIncomplete && !message.isRunCancelled
            && message.pendingApproval == nil
            && !message.content.contains(where: \.hasPendingToolApproval)
            && !message.content.contains { DeskReceipt($0) != nil }
            // Explicit parent updates stay inline, in their original order with the answer.
            && !message.content.contains { $0.type == "intermediate_text"
                && $0.contentItemId?.hasPrefix("subagent_update_") == true && hasText($0) }
    }

    static func items(in message: ChatMessage, intermediate: Bool, reasoning: Bool, tools: Bool, audio: Bool = true) -> [MessageContentItem] {
        message.content.filter { item in
            switch item.type {
            case "intermediate_text": return (intermediate || item.contentItemId?.hasPrefix("subagent_update_") == true) && hasText(item)
            case "reasoning_text": return reasoning && hasText(item)
            case "tool_invocation":
                return item.functionName != "submit_tool_approval_decision"
                    && (tools || (!message.isUser && message.isAssistantRole && item.isCompletedAnswer) || (message.isPending && generationProgress(item) != nil) || !ImageResultProjection.images(item).isEmpty
                        || !VideoResultProjection.videos(item).isEmpty || (audio && !MusicResultProjection.tracks(item).isEmpty)
                        || item.hasPendingToolApproval || (!message.isUser && DeskReceipt(item) != nil))
            case "image": return SavedImageReference(item) != nil
            case "video": return item.mediaId != nil || item.fileName != nil
            case "audio": return (audio && item.mediaId?.isEmpty == false) || (message.isUser && item.fileName != nil)
            case "text": return hasText(item)
            default: return false
            }
        }
    }

    static func isVisible(_ message: ChatMessage, intermediate: Bool, reasoning: Bool, tools: Bool) -> Bool {
        !message.isEmptySettledRunRow && (!items(in: message, intermediate: intermediate, reasoning: reasoning, tools: tools).isEmpty
            || (reasoning && !message.streamingReasoningText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            || !(message.webSources?.viewableEntries.isEmpty ?? true)
            || !message.legacyImageURLs.isEmpty || !(message.conversationSources?.isEmpty ?? true)
            || message.isPending || message.isIncomplete || message.isRunCancelled || message.pendingApproval != nil)
    }

    private static func hasText(_ item: MessageContentItem) -> Bool {
        !(item.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }
}

struct RunStatusAnchors {
    let rows: [String: RunDTO]
    let unanchored: [RunDTO]
    let withoutReply: [String: [RunDTO]]

    init(messages: [ChatMessage], runs: [RunDTO], visible: (ChatMessage) -> Bool) {
        let byRun = Dictionary(runs.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let byResult = Dictionary(runs.compactMap { run in run.resultMessageId.map { ($0, run) } },
                                  uniquingKeysWith: { _, latest in latest })
        func run(for message: ChatMessage) -> RunDTO? {
            message.runId.flatMap { byRun[$0] }
                ?? message.backendMessageId.flatMap { byResult[$0] } ?? byResult[message.id]
        }
        let voiceRuns = Set(messages.filter(\.isVoiceMessage).compactMap { run(for: $0)?.id })
        var anchored = Set<String>()
        var rows: [String: RunDTO] = [:]
        for message in messages where !message.isUser && !message.isVoiceMessage && visible(message) {
            guard let run = run(for: message), !voiceRuns.contains(run.id), anchored.insert(run.id).inserted else { continue }
            rows[message.id] = run
        }
        var missing: [String: [RunDTO]] = [:]
        for run in runs where run.status == .cancelled || run.status == .failed {
            guard let trigger = run.triggerMessageId,
                  !anchored.contains(run.id), !voiceRuns.contains(run.id) else { continue }
            missing[trigger, default: []].append(run)
        }
        self.withoutReply = missing
        self.rows = rows
        self.unanchored = runs.filter { $0.isActive && !anchored.contains($0.id) && !voiceRuns.contains($0.id) }
    }
}
