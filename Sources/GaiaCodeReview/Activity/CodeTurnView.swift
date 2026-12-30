import GaiaSDK
import SwiftUI

/// Only the host that owns the paired workspace may offer playback.
public struct CodeAnswerReader {
    let reading: Bool
    let toggle: () -> Void

    public init(reading: Bool, toggle: @escaping () -> Void) {
        self.reading = reading
        self.toggle = toggle
    }
}

/// Shared by the paired Activity pane and Assistant's session history.
public struct CodeTurnView: View {
    public enum DraftAction: Equatable {
        case reusePrompt(String), quoteReply(String)
    }

    private let turn: CodeSession.Turn
    private let load: CodeDetailLoader?
    private var transcript: AgentTranscriptLoader?
    private let openFile: ((String) -> Void)?
    private let latest: Bool
    private let reader: CodeAnswerReader?
    private var attachments: SavedCodeAttachments?
    private var onDraft: ((DraftAction) -> Void)?
    private var allowQuote = true
    @State private var showingDetails = false
    @State private var showingWork: Bool?
    @State private var expandedTools = Set<String>()
    @State private var expandedSummaries = Set<String>()

    public init(turn: CodeSession.Turn) {
        self.turn = turn
        latest = true
        reader = nil
        load = nil
        openFile = nil
    }

    public init(turn: CodeSession.Turn, api: CodeSessionsClient, sessionID: String, latest: Bool = true,
                reader: CodeAnswerReader? = nil,
                isCurrent: @escaping () -> Bool = { true }, openFile: ((String) -> Void)? = nil) {
        self.turn = turn
        self.latest = latest
        self.reader = reader
        self.openFile = openFile
        if let activity = turn.activity, activity.agents?.isEmpty == false {
            let activityID = activity.id
            transcript = { id, before in
                guard isCurrent() else { throw CancellationError() }
                let page = try await api.agentTranscript(
                    sessionID: sessionID, activityID: activityID, agentID: id, before: before)
                guard isCurrent() else { throw CancellationError() }
                return page
            }
        }
        if let items = turn.attachments, !items.isEmpty {
            attachments = SavedCodeAttachments(items, api: api, sessionID: sessionID, isCurrent: isCurrent)
        }
        load = { entry in
            guard isCurrent() else { throw CancellationError() }
            let result = try await api.activityDetail(sessionID: sessionID, entry: entry)
            guard isCurrent() else { throw CancellationError() }
            return result
        }
    }

    /// Opt in only when this workspace can accept follow-up drafts.
    /// Keep the original message text separate from rendered Markdown and activity.
    public func draftActions(allowQuote: Bool = true, _ action: ((DraftAction) -> Void)?) -> Self {
        var copy = self
        copy.onDraft = action
        copy.allowQuote = allowQuote
        return copy
    }

    var promptAction: DraftAction? {
        guard onDraft != nil, let prompt = turn.prompt,
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return .reusePrompt(prompt)
    }

    var replyAction: DraftAction? {
        guard onDraft != nil, allowQuote,
              turn.activity == nil || turn.activity?.status == "completed",
              let summary = visibleSummary, !Self.isStopNotice(summary),
              !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return .quoteReply(summary)
    }

    /// Only a standalone notice can repeat an outcome. Keep any explanatory text.
    public static func isStopNotice(_ text: String?) -> Bool {
        guard let text, text.utf8.count <= 64 else { return false }
        switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "stopped", "stopped.", "task stopped", "task stopped.": return true
        default: return false
        }
    }

    private var visibleSummary: String? {
        guard let summary = turn.summary, !summary.isEmpty,
              !(turn.activity?.status == "stopped" && Self.isStopNotice(summary)) else { return nil }
        return summary
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            attachments
            if let prompt = turn.prompt, !prompt.isEmpty {
                VStack(alignment: .trailing, spacing: 2) {
                    CodeUserMessage(question: prompt, sentModel: turn.model)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("activity.prompt")
                    if let promptAction {
                        draftButton(promptAction, title: "Reuse prompt", icon: "arrow.uturn.backward",
                                    id: "code.prompt.reuse")
                    }
                }
            }
            if let activity = turn.activity {
                work(activity)
            } else if turn.clarifications?.isEmpty == false {
                DisclosureGroup("Work history") { CodeClarifications(turn: turn) }
                    .accessibilityIdentifier("code.run.work")
            }
            if let summary = visibleSummary {
                VStack(alignment: .leading, spacing: 6) {
                    CodeMessage(summary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("GAIA")
                    HStack(spacing: 4) {
                        CodeResponseActions(answer: summary, reader: reader)
                        if let replyAction {
                            draftButton(replyAction, title: "Quote reply", icon: "quote.bubble",
                                        id: "code.answer.quote")
                        }
                        if turn.activity != nil { runMenu }
                    }
                    .font(.callout)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .textSelection(.disabled)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func draftButton(_ action: DraftAction, title: String, icon: String, id: String) -> some View {
        Button { onDraft?(action) } label: {
            ViewThatFits(in: .horizontal) {
                Label(title, systemImage: icon).fixedSize()
                Image(systemName: icon)
            }
            .padding(.horizontal, 5)
            .frame(minWidth: activityHitHeight, minHeight: activityHitHeight)
            .contentShape(Rectangle())
        }
        .font(.subheadline)
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .textSelection(.disabled)
        .accessibilityLabel(Text(title))
        .accessibilityHint("Adds this message to your follow-up draft for editing.")
        .accessibilityIdentifier(id)
        .help(Text(title))
    }

    private var runMenu: some View {
        Menu {
            Button("Inspect run details", systemImage: "info.circle") { showingDetails = true }
        } label: {
            Image(systemName: "ellipsis")
                .frame(minWidth: max(34, activityHitHeight), minHeight: activityHitHeight)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Run options")
        .accessibilityIdentifier("code.run.options")
        .help("Run options")
    }

    private func work(_ activity: CodeSession.Activity) -> some View {
        let replies = turn.clarifications ?? []
        let expanded = showingWork ?? (latest && (activity.status == "running"
            || (replies.isEmpty && activity.entries.contains { $0.kind == "tool" && $0.operation != nil })))
        // A collapsed historical turn only needs its disclosure and most recent notice.
        let omitted = (activity.omitted ?? 0) > 0
        let canExpand = omitted || !replies.isEmpty || activity.entries.contains(where: CodeActivityBlock.visible)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if canExpand {
                    Button { showingWork = !expanded } label: {
                        HStack(spacing: 7) {
                            workLabel(activity)
                            ActivityChevron(expanded: expanded)
                        }
                        .frame(minHeight: activityHitHeight)
                        .contentShape(Rectangle())
                    }
                    .textSelection(.disabled)
                    .accessibilityIdentifier("code.run.work")
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                } else {
                    workLabel(activity)
                }
                Spacer(minLength: 0)
                if visibleSummary == nil { runMenu }
            }
            .font(.callout.weight(.medium))
            .buttonStyle(.plain)
            .foregroundStyle(.primary.opacity(0.78))
            if let agents = activity.agents, !agents.isEmpty {
                CodeAgentsView(agents: agents, load: transcript)
                    .id(activity.id)
            }
            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    if let omitted = activity.omitted, omitted > 0 {
                        Text("\(omitted) earlier updates omitted").font(.caption)
                    }
                    ForEach(CodeActivityBlock.blocks(activity.entries, clarifications: replies, omitted: omitted)) { block in
                        if let item = block.clarification {
                            CodeClarificationRow(item: item, resolvedAt: block.resolvedAt)
                        } else if block.isTool, block.entries.first?.operation != nil {
                            CodeToolGroup(block: block, load: load, openFile: openFile, expanded: Binding(
                                get: { expandedTools.contains(block.id) },
                                set: { show in
                                    if show { expandedTools.insert(block.id) }
                                    else { expandedTools.remove(block.id) }
                                }))
                        } else if let entry = block.entries.first {
                            switch entry.kind {
                            case "reasoning": reasoning(entry, block: block)
                            case "compaction": compaction(entry)
                            default: update(entry)
                            }
                        }
                    }
                }
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Capsule().fill(.tertiary).frame(width: 2) }
            } else {
                if activity.status == "running",
                   let latest = activity.entries.last(where: { $0.kind == "progress" || $0.kind == "tool" }) {
                    update(latest).lineLimit(3)
                }
                if let notice = activity.entries.last(where: { $0.kind == "compaction" }) {
                    compaction(notice)
                }
            }
        }
        .sheet(isPresented: $showingDetails) {
            RunDetails(activity: activity, model: turn.model, effort: turn.reasoningEffort)
        }
    }

    private func update(_ entry: CodeSession.Activity.Entry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: entry.kind == "tool" ? "terminal" : "arrow.turn.down.right")
                .font(.caption)
                .accessibilityHidden(true)
            Text(verbatim: entry.text).textSelection(.enabled)
        }
        .font(.callout)
        .foregroundStyle(.primary.opacity(0.78))
    }

    @ViewBuilder
    private func workLabel(_ activity: CodeSession.Activity) -> some View {
        if activity.status == "running" {
            // The live timer names the disclosure. AppKit otherwise exposes it as a progress indicator.
            ProgressView().controlSize(.small).accessibilityHidden(true)
            TimelineView(.periodic(from: .now, by: 1)) { clock in
                if let duration = elapsed(activity, now: clock.date) {
                    Text("Working for \(duration)").monospacedDigit()
                } else {
                    Text("Working")
                }
            }
        } else {
            let duration = elapsed(activity, now: Date())
            switch activity.status {
            case "failed":
                Label {
                    if let duration { Text("Failed after \(duration)") } else { Text("Failed") }
                } icon: { Image(systemName: "exclamationmark.triangle") }
                .foregroundStyle(.orange)
            case "stopped":
                Label {
                    if let duration { Text("Stopped after \(duration)") } else { Text("Stopped") }
                } icon: { Image(systemName: "stop.circle") }
            default:
                if let duration { Text("Worked for \(duration)") }
                else if activity.status == "completed" { Text("Completed") }
            }
        }
    }

    private func elapsed(_ activity: CodeSession.Activity, now: Date) -> String? {
        guard let interval = activity.duration(now: now) else { return nil }
        return Duration.seconds(interval.rounded(.down))
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow))
    }

    private func compaction(_ entry: CodeSession.Activity.Entry) -> some View {
        Label {
            Text(verbatim: entry.text)
        } icon: {
            Image(systemName: "text.line.first.and.arrowtriangle.forward")
        }
        .font(.callout).foregroundStyle(.secondary)
        .accessibilityIdentifier("code.run.compaction")
    }

    private func reasoning(_ entry: CodeSession.Activity.Entry, block: CodeActivityBlock) -> some View {
        CodeReasoningSummary(
            text: entry.text,
            position: block.reasoningPosition,
            count: block.reasoningCount,
            expanded: expandedSummaries.contains(block.id)
        ) {
            if expandedSummaries.contains(block.id) {
                expandedSummaries.remove(block.id)
            } else {
                expandedSummaries.insert(block.id)
            }
        }
    }
}

/// Native pointer spacing on Mac, a full touch target on iPhone and iPad.
#if os(macOS)
let activityHitHeight: CGFloat = 30
#else
let activityHitHeight: CGFloat = 44
#endif

struct ActivityChevron: View {
    let expanded: Bool

    var body: some View {
        Image(systemName: expanded ? "chevron.down" : "chevron.right")
            .font(.footnote.weight(.semibold))
            .frame(width: 16)
            .accessibilityHidden(true)
    }
}

struct RunDetails: View {
    let activity: CodeSession.Activity
    let model: String?
    let effort: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Status", value: activity.status.capitalized)
                    if let model, !model.isEmpty {
                        LabeledContent("Model", value: model)
                    }
                    if let effort, !effort.isEmpty {
                        let title = CodeReasoning.level(effort).title
                        LabeledContent("Reasoning", value: title)
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("Reasoning")
                            .accessibilityValue(title)
                            .accessibilityIdentifier("code.run.effort")
                    }
                    if let start = activity.start {
                        LabeledContent("Started", value: start.formatted(date: .abbreviated, time: .standard))
                    }
                    if let finish = activity.finish {
                        LabeledContent("Finished", value: finish.formatted(date: .abbreviated, time: .standard))
                    }
                }
                if let context = activity.latestContext, let percent = context.percentage {
                    Section {
                        LabeledContent("Context used", value: percent)
                        ContextTokenRows(context: context)
                    } header: {
                        Text("Last model request")
                    } footer: {
                        Text(context.explanation)
                    }
                } else {
                    Section("Last model request") {
                        LabeledContent("Context used", value: "Unavailable")
                    }
                }
                if activity.inputTokens != nil || activity.outputTokens != nil {
                    Section("Run totals") {
                        if let input = activity.inputTokens { LabeledContent("Input", value: input.formatted()) }
                        if let output = activity.outputTokens { LabeledContent("Output", value: output.formatted()) }
                    }
                }
                Section("Run ID") {
                    Text(verbatim: activity.id).font(.callout.monospaced())
                }
            }
            .textSelection(.enabled)
            .formStyle(.grouped)
            .navigationTitle("Run details")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 450, idealHeight: 640)
        #else
        .presentationDetents([.large])
        #endif
    }
}
