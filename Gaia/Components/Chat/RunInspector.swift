import GaiaSDK
import SwiftUI
import UniformTypeIdentifiers

struct InspectRunSelection: Identifiable {
    let id: String
    var isConversation = false
    let scope = RunAccountScope()
}

/// The first run opened from a conversation is the lead, regardless of navigation animation timing.
struct InspectionTurnDestination: Hashable {
    let runId: String
}

private struct EvaluationDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(_ sample: RunEvaluationSample) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        data = try encoder.encode(sample)
    }

    init(configuration _: ReadConfiguration) throws {
        throw CocoaError(.fileReadUnsupportedScheme)
    }

    func fileWrapper(configuration _: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct RunInspector: View {
    let selection: InspectRunSelection
    let client: RunsClient
    @State private var detent: PresentationDetent = .large
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if selection.isConversation {
                    ConversationInspector(conversationId: selection.id, scope: selection.scope, client: client)
                        .navigationTitle("Inspect conversation")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { closeButton }
                } else {
                    page(selection.id)
                }
            }
            .navigationDestination(for: InspectionTurnDestination.self) { page($0.runId) }
            .navigationDestination(for: String.self) { page($0, isChild: true) }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .onReceive(NotificationCenter.default.publisher(for: .gaiaSessionEnding)) { _ in dismiss() }
        .onReceive(NotificationCenter.default.publisher(for: .gaiaAuthorizationChanged)) { _ in
            if !selection.scope.current { dismiss() }
        }
    }

    private func page(_ id: String, isChild: Bool = false) -> some View {
        RunInspectorPage(runId: id, scope: selection.scope, client: client)
            .id(id)
            .navigationTitle(isChild ? "Inspect subagent" : "Inspect run")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { closeButton }
    }

    private var closeButton: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
    }
}

private struct RunInspectorPage: View {
    let runId: String
    let scope: RunAccountScope
    let client: RunsClient
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var run: RunInspection?
    @State private var teamReport: TeamInspectionReport?
    @State private var failure: String?
    @State private var pending: Operation? = .refresh
    @State private var sample: EvaluationDocument?
    @State private var exporting = false
    @State private var feedback: RunFeedback?
    @State private var choosingReason = false
    @State private var showAll = false
    @State private var copied: String?

    private enum Operation: Equatable {
        case refresh
        case rate(RunFeedback)
        case export
    }

    var body: some View {
        Group {
            if let run, scope.current {
                GeometryReader { geometry in
                    let wide = geometry.size.width >= 680 && !typeSize.isAccessibilitySize
                    HStack(spacing: 0) {
                        if wide {
                            List {
                                summary(run)
                                tree(run)
                            }
                                .frame(width: min(355, geometry.size.width * 0.39))
                            Divider()
                        }
                        List {
                            if !wide { summary(run) }
                            if let failure { errorRow(failure) }
                            if let teamReport { TeamInspector(report: teamReport) }
                            if !wide { tree(run) }
                            if let diagnostics = run.diagnostics {
                                OperationWaterfall(run: run, diagnostics: diagnostics)
                            }
                            timeline(run)
                            costs(run)
                            if let versions = run.versions {
                                InspectionVersions(versions: versions)
                            }
                            context(run)
                            actions(run)
                        }
                    }
                }
            } else if let failure {
                ContentUnavailableView {
                    Label("Inspection unavailable", systemImage: "clock.badge.exclamationmark")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Try again") { pending = .refresh }
                        .buttonStyle(.bordered)
                        .disabled(pending != nil)
                }
            } else {
                ProgressView("Loading run…")
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if pending != nil {
                    ProgressView().accessibilityLabel("Updating run")
                } else {
                    Button("Refresh", systemImage: "arrow.clockwise") { pending = .refresh }
                }
            }
        }
        .task(id: pending) { if let pending { await perform(pending) } }
        .fileExporter(isPresented: $exporting, document: sample, contentType: .json,
                      defaultFilename: "gaia-evaluation-sample") { result in
            sample = nil
            if case .failure = result { failure = "Couldn’t save the evaluation sample." }
        }
    }

    private func perform(_ operation: Operation) async {
        guard scope.current else { return }
        failure = nil
        // Only a refresh can safely restart after navigating to a child run and back.
        defer {
            if pending == operation && (operation != .refresh || !Task.isCancelled) { pending = nil }
        }
        do {
            switch operation {
            case .refresh:
                let snapshot = try await client.getRunInspection(runId)
                guard scope.current, !Task.isCancelled else { return }
                run = snapshot
                teamReport = snapshot.team.map { TeamInspectionReport(team: $0, run: snapshot) }
                feedback = snapshot.feedback
            case .rate(let rating):
                try await client.submitRunFeedback(runId, feedback: rating)
                guard scope.current, !Task.isCancelled else { return }
                feedback = rating
            case .export:
                let reviewed = try await client.getEvaluationSample(runId)
                guard scope.current, !Task.isCancelled else { return }
                sample = try EvaluationDocument(reviewed)
                exporting = true
            }
        } catch {
            guard scope.current, !Task.isCancelled else { return }
            switch operation {
            case .refresh:
                failure = run == nil
                    ? "Check the connection and whether this run is still available."
                    : "Refresh failed. Showing the previous snapshot."
            case .rate:
                failure = "Couldn’t confirm feedback. Refresh to check before trying again."
            case .export:
                failure = "Couldn’t prepare an evaluation sample for this run."
            }
        }
    }

    private func errorRow(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle").font(.subheadline)
    }

    private func summary(_ snapshot: RunInspection) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    RunBadge(status: snapshot.status)
                    Spacer()
                    if let elapsed = InspectionTime.between(snapshot.createdAt, snapshot.completedAt) {
                        Text(InspectionTime.format(elapsed)).monospacedDigit().font(.headline)
                    }
                }
                Text(snapshot.model ?? "Model unavailable").font(.headline).textSelection(.enabled)
                if let start = RunStatusPresentation.timestamp(snapshot.createdAt) {
                    Text(start.formatted(date: .abbreviated, time: .standard))
                        .foregroundStyle(.secondary).font(.subheadline)
                }
                if let origin = snapshot.origin {
                    Text(inspectionLabel(origin)).font(.caption).foregroundStyle(.secondary)
                }
                if ["running", "queued"].contains(snapshot.status), let detail = snapshot.statusDetail {
                    Text(inspectionLabel(detail)).font(.subheadline)
                }
            }.padding(.vertical, 4)
            if let wait = InspectionTime.approvalWait(snapshot),
               let elapsed = InspectionTime.between(snapshot.createdAt, snapshot.completedAt) {
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("Approval wait", value: InspectionTime.format(wait))
                    ProgressView(value: min(wait, elapsed), total: elapsed).accessibilityHidden(true)
                    LabeledContent("Other time", value: InspectionTime.format(max(0, elapsed - wait)))
                }
                .font(.subheadline)
                .monospacedDigit()
            }
            if snapshot.usage.reservations == 0 {
                Text("No model usage records").foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    if snapshot.team != nil { Text("Lead only").font(.caption.weight(.medium)) }
                    TokenSummary(usage: snapshot.usage)
                }
            }
            ForEach(snapshot.gaps, id: \.self) { gap in
                switch gap {
                case "snapshot_unavailable": errorRow("The admission snapshot is unavailable.")
                case "events_unavailable": errorRow("Run events are unavailable.")
                case "records_limited": errorRow("Only the latest records are included in totals and events.")
                default: errorRow("Some records are missing.")
                }
            }
            ForEach(snapshot.diagnostics?.warnings ?? [], id: \.self) { errorRow(inspectionLabel($0)) }
            if snapshot.feedbackEnabled == true, ["completed", "failed", "cancelled"].contains(snapshot.status) {
                ratingButtons
            }
        } footer: {
            if ["running", "queued"].contains(snapshot.status) { Text("Refresh for the latest saved activity.") }
        }
    }

    private var ratingButtons: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                ratingPrompt
                Spacer()
                choices
            }
            VStack(alignment: .leading) {
                ratingPrompt
                HStack { choices }
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(pending != nil)
        .confirmationDialog("What went wrong?", isPresented: $choosingReason, titleVisibility: .visible) {
            ForEach(RunFeedback.Reason.allCases, id: \.rawValue) { reason in
                Button(reason.title) { pending = .rate(RunFeedback(rating: .negative, reason: reason)) }
            }
            Button("Skip reason") { pending = .rate(RunFeedback(rating: .negative)) }
            Button(dismissing: "Cancel", role: .cancel)
        }
    }

    private var ratingPrompt: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Helpful?")
            if let feedback {
                Text(feedback.reason?.title ?? "Feedback saved")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var choices: some View {
        Button("Helpful", systemImage: feedback?.rating == .positive ? "hand.thumbsup.fill" : "hand.thumbsup") {
            pending = .rate(RunFeedback(rating: .positive))
        }
        .accessibilityAddTraits(feedback?.rating == .positive ? .isSelected : [])
        Button("Not helpful", systemImage: feedback?.rating == .negative ? "hand.thumbsdown.fill" : "hand.thumbsdown") {
            choosingReason = true
        }
        .accessibilityAddTraits(feedback?.rating == .negative ? .isSelected : [])
    }

    @ViewBuilder private func tree(_ run: RunInspection) -> some View {
        if let tree = run.tree, tree.nodes.count > 1 || tree.partial {
            Section("Execution tree") {
                if tree.partial { errorRow("The tree or its usage history is incomplete.") }
                ForEach(InspectionBranch.ordered(tree.nodes)) { row in
                    if row.id == runId {
                        row.label(assignment: teamReport == nil ? nil : "Lead")
                    } else {
                        NavigationLink(value: row.id) {
                            row.label(assignment: teamReport?.assignment(for: row.id))
                        }
                    }
                }
                DisclosureGroup("Whole task usage") { UsageDetail(usage: tree.usage) }
            }
        }
    }

    private func timeline(_ run: RunInspection) -> some View {
        Section("Timeline") {
            if run.timeline.isEmpty { Text("No retained events").foregroundStyle(.secondary) }
            let indices = Array(run.timeline.indices)
            let collapsed = !showAll && indices.count > 8
            ForEach(collapsed ? Array(indices.prefix(6) + indices.suffix(1)) : indices, id: \.self) { index in
                if collapsed && index == indices.count - 1 {
                    Button("Show all \(indices.count) events") { showAll = true }
                }
                InspectionEventRow(event: run.timeline[index], runId: runId)
            }
        }
    }

    private func costs(_ run: RunInspection) -> some View {
        Section {
            DisclosureGroup("Usage and cost") { UsageDetail(usage: run.usage) }
        } footer: {
            Text("This run only. Cached input and reasoning tokens are subsets. Costs exclude budget holds.")
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func context(_ run: RunInspection) -> some View {
        Section {
            DisclosureGroup("Context and identifiers") {
                let context = run.context
                LabeledContent("History", value: countLabel(context.historyMessages))
                LabeledContent("Available tools", value: countLabel(context.availableTools))
                LabeledContent("Memories", value: countLabel(context.memoryClaims))
                LabeledContent("Compactions", value: countLabel(context.compactions))
                LabeledContent("Counting skips", value: countLabel(context.contextCountingSkips))
                if let scope = context.scope { LabeledContent("Scope", value: inspectionLabel(scope)) }
                if let diagnostics = run.diagnostics?.context {
                    ForEach(diagnostics.keys.sorted(), id: \.self) { key in
                        LabeledContent(inspectionLabel(key), value: countLabel(diagnostics[key]))
                    }
                }
                copy("Run ID", run.runId)
                if let trace = run.admissionTraceId {
                    copy("Admission trace ID", trace)
                    Text("Worker attempts have separate traces. Search in Grafana Explore over the run’s time range.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let encoded = try? JSONEncoder().encode(run.runId) {
                        copy("Loki query", #"{service_name=~".+"} | gaia_run_id = "# + String(decoding: encoded, as: UTF8.self))
                    }
                }
            }
        }
    }

    private func copy(_ label: String, _ value: String) -> some View {
        Button {
            UIPasteboard.general.string = value
            copied = label
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(copied == label ? "Copied \(label)" : label)
                    Text(verbatim: value).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: copied == label ? "checkmark" : "doc.on.doc")
            }
        }.accessibilityHint("Copy to clipboard")
    }

    private func actions(_: RunInspection) -> some View {
        Section {
            Button("Export evaluation sample", systemImage: "square.and.arrow.up") { pending = .export }
                .disabled(pending != nil)
        } footer: {
            Text("Sanitized JSON omits messages, tool inputs and results, model names and IDs. Review it before sharing.")
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private extension RunFeedback.Reason {
    var title: String {
        switch self {
        case .incorrect: "Incorrect answer"
        case .wrongTool: "Wrong tool"
        case .incomplete: "Incomplete task"
        case .slow: "Too slow"
        case .instructions: "Didn’t follow instructions"
        case .other: "Other"
        }
    }
}
