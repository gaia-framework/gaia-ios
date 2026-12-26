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
    private let turn: CodeSession.Turn
    private let load: CodeDetailLoader?
    private let openFile: ((String) -> Void)?
    private let latest: Bool
    private let reader: CodeAnswerReader?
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
        load = { entry in
            guard isCurrent() else { throw CancellationError() }
            let result = try await api.activityDetail(sessionID: sessionID, entry: entry)
            guard isCurrent() else { throw CancellationError() }
            return result
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let prompt = turn.prompt, !prompt.isEmpty {
                CodeUserMessage(question: prompt, sentModel: turn.model)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("activity.prompt")
            }
            if let activity = turn.activity {
                work(activity)
            }
            CodeClarifications(turn: turn)
            if let summary = turn.summary, !summary.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    CodeMessage(summary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("GAIA")
                    HStack(spacing: 4) {
                        CodeResponseActions(answer: summary, reader: reader)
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
        let expanded = showingWork ?? (latest && (activity.status == "running"
            || activity.entries.contains { $0.kind == "tool" && $0.operation != nil }))
        // A collapsed historical turn only needs its disclosure and most recent notice.
        let canExpand = (activity.omitted ?? 0) > 0 || activity.entries.contains(where: CodeActivityBlock.visible)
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
                if turn.summary?.isEmpty != false { runMenu }
            }
            .font(.callout.weight(.medium))
            .buttonStyle(.plain)
            .foregroundStyle(.primary.opacity(0.78))
            if expanded {
                VStack(alignment: .leading, spacing: 9) {
                    if let omitted = activity.omitted, omitted > 0 {
                        Text("\(omitted) earlier updates omitted").font(.caption)
                    }
                    ForEach(CodeActivityBlock.blocks(activity.entries)) { block in
                        if block.isTool, block.entries.first?.operation != nil {
                            CodeToolGroup(block: block, load: load, openFile: openFile, expanded: Binding(
                                get: { expandedTools.contains(block.id) },
                                set: { show in
                                    if show { expandedTools.insert(block.id) }
                                    else { expandedTools.remove(block.id) }
                                }))
                        } else if let entry = block.entries.first {
                            switch entry.kind {
                            case "reasoning": reasoning(entry, id: block.id)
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
            ProgressView().controlSize(.small)
            TimelineView(.periodic(from: .now, by: 1)) { clock in
                if let duration = elapsed(activity, now: clock.date) {
                    Text("Working for \(duration)").monospacedDigit()
                } else {
                    Text("Working")
                }
            }
        } else {
            switch activity.status {
            case "failed":
                Label("Failed", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            case "stopped":
                Label("Stopped", systemImage: "stop.circle")
            default:
                EmptyView()
            }
            if let duration = elapsed(activity, now: Date()) {
                Text("Worked for \(duration)")
            } else if activity.status == "completed" {
                Text("Completed")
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

    private func reasoning(_ entry: CodeSession.Activity.Entry, id: String) -> some View {
        let expanded = expandedSummaries.contains(id)
        let title = expanded ? "Hide reasoning" : "Show reasoning"
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                if expanded { expandedSummaries.remove(id) } else { expandedSummaries.insert(id) }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "lightbulb")
                        .frame(width: 16)
                        .accessibilityHidden(true)
                    Text(verbatim: title)
                    Spacer(minLength: 4)
                    ActivityChevron(expanded: expanded)
                }
                .frame(maxWidth: .infinity, minHeight: activityHitHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .textSelection(.disabled)
            .accessibilityIdentifier("code.run.reasoning")
            .accessibilityLabel(title)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityHint("Toggles the model’s summary for this update.")
            if expanded {
                Text(verbatim: entry.text)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .padding(.leading, 23)
            }
        }
        .font(.callout)
        .foregroundStyle(.primary.opacity(0.78))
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
