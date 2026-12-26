import GaiaSDK
import SwiftUI

/// Shared by the paired Activity pane and Assistant's session history.
public struct CodeTurnView: View {
    private let turn: CodeSession.Turn
    private let load: CodeDetailLoader?
    private let openFile: ((String) -> Void)?
    private let latest: Bool
    @State private var showingDetails = false
    @State private var showingWork: Bool?
    @State private var expandedTools = Set<String>()
    @State private var showingReasoning = false

    public init(turn: CodeSession.Turn) {
        self.turn = turn
        latest = true
        load = nil
        openFile = nil
    }

    public init(turn: CodeSession.Turn, api: CodeSessionsClient, sessionID: String, latest: Bool = true,
                isCurrent: @escaping () -> Bool = { true }, openFile: ((String) -> Void)? = nil) {
        self.turn = turn
        self.latest = latest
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
                Text(verbatim: prompt)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityLabel(Text("You: \(prompt)"))
            }
            if let activity = turn.activity {
                work(activity)
                reasoning(activity.reasoning)
                let compactions = activity.compactions
                ForEach(compactions.indices, id: \.self) { index in
                    Label {
                        Text(verbatim: compactions[index].text)
                    } icon: {
                        Image(systemName: "text.line.first.and.arrowtriangle.forward")
                    }
                    .font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("code.run.compaction")
                }
            }
            CodeClarifications(turn: turn)
            if let summary = turn.summary, !summary.isEmpty {
                CodeMessage(summary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("GAIA")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func work(_ activity: CodeSession.Activity) -> some View {
        let updates = CodeActivityBlock.blocks(activity.entries)
        let hasOperations = activity.entries.contains { $0.kind == "tool" && $0.operation != nil }
        let expanded = showingWork ?? (latest && hasOperations)
        let canExpand = !updates.isEmpty || (activity.omitted ?? 0) > 0
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if canExpand {
                    Button { showingWork = !expanded } label: {
                        HStack(spacing: 7) {
                            workLabel(activity)
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(.caption.weight(.semibold))
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("code.run.work")
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                } else {
                    workLabel(activity)
                }
                Spacer(minLength: 0)
                Menu {
                    Button("Inspect run details", systemImage: "info.circle") { showingDetails = true }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(minWidth: 34, minHeight: 32)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Run options")
                .accessibilityIdentifier("code.run.options")
                .help("Run options")
            }
            .font(.callout.weight(.medium))
            .buttonStyle(.plain)
            .foregroundStyle(.primary.opacity(0.78))
            if expanded {
                VStack(alignment: .leading, spacing: 9) {
                    if let omitted = activity.omitted, omitted > 0 {
                        Text("\(omitted) earlier updates omitted").font(.caption)
                    }
                    ForEach(updates) { block in
                        if block.isTool, block.entries.first?.operation != nil {
                            CodeToolGroup(block: block, load: load, openFile: openFile, expanded: Binding(
                                get: { expandedTools.contains(block.id) },
                                set: { show in
                                    if show { expandedTools.insert(block.id) }
                                    else { expandedTools.remove(block.id) }
                                }))
                        } else if let entry = block.entries.first {
                            update(entry)
                        }
                    }
                }
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Capsule().fill(.tertiary).frame(width: 2) }
            } else if activity.status == "running", let latest = updates.last?.entries.last {
                update(latest).lineLimit(3)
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

    @ViewBuilder
    private func reasoning(_ entries: [CodeSession.Activity.Entry]) -> some View {
        if !entries.isEmpty {
            let label = showingReasoning ? "Hide reasoning" : "Show reasoning"
            VStack(alignment: .leading, spacing: 8) {
                Button { showingReasoning.toggle() } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "lightbulb")
                        Text(verbatim: entries.count == 1 ? label : "\(label) (\(entries.count))")
                            .monospacedDigit()
                        Image(systemName: showingReasoning ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                    }
                    .font(.callout)
                    .frame(minHeight: 30)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("code.run.reasoning")
                .accessibilityLabel(entries.count == 1 ? label : "\(label) (\(entries.count))")
                .accessibilityValue(showingReasoning ? "Expanded" : "Collapsed")
                if showingReasoning {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(entries.indices, id: \.self) { index in
                            if index > 0 { Divider() }
                            Text(verbatim: entries[index].text)
                                .font(.callout)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Capsule().fill(.tertiary).frame(width: 2) }
                }
            }
            .foregroundStyle(.primary.opacity(0.78))
        }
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
                if let context = activity.context, let percent = context.percentage {
                    Section {
                        LabeledContent("Context used", value: percent)
                        ContextTokenRows(context: context)
                    } header: {
                        Text("Last model request")
                    } footer: {
                        Text(context.explanation)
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
