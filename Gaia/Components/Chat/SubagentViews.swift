import GaiaSDK
import SwiftUI

/// Compact progress text uses native inline formatting without interactive nested links.
enum SubagentPreview {
    static func formatted(_ text: String) -> AttributedString {
        var value =
            (try? AttributedString(
                markdown: text,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        for run in Array(value.runs) where run.link != nil { value[run.range].link = nil }
        return value
    }
}

struct SubagentActivityLink: View {
    @ObservedObject var activity: SubagentActivityModel
    let parentRunId: String
    let open: () -> Void
    var isListRow = false

    private var workers: [Subagent] {
        guard let parent = activity.activities.first(where: { $0.id == parentRunId })?.parent else {
            return []
        }
        return SubagentInspectionSelection(conversationId: parent.conversationId, parentRunId: parentRunId)
            .workers(in: activity.activities)
    }

    private var status: String? {
        let statuses = workers.map { activity.statusLabel(for: $0) }
        return ["Needs approval", "Needs attention", "Paused for recovery", "Paused for budget", "Confirming decision", "Stopping", "Closing", "Working", "Queued", "Waiting"]
            .first { statuses.contains($0) }
    }

    var body: some View {
        if !workers.isEmpty {
            Button(action: open) {
                HStack(spacing: 10) {
                    Image(systemName: "person.2")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("Subagents")
                                .fontWeight(.medium)
                            Text(workers.count, format: .number)
                                .font(.caption.weight(.medium))
                                .monospacedDigit()
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                        }
                        if let status {
                            Text(status)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    if isListRow { Spacer(minLength: 12) }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
                .foregroundStyle(.primary)
                .padding(.horizontal, isListRow ? 0 : 12)
                .padding(.vertical, 10)
                .frame(maxWidth: isListRow ? .infinity : nil, minHeight: 44, alignment: .leading)
                .background(isListRow ? Color.clear : Color(uiColor: .secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(.primary.opacity(isListRow ? 0 : 0.08), lineWidth: 0.5)
                }
                .contentShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Subagents, \(workers.count)" + (status.map { ", " + $0 } ?? ""))
            .accessibilityHint("View workers, activity and results for this task")
            .accessibilityIdentifier("subagents.open.\(parentRunId)")
        }
    }
}

struct SubagentOverviewView: View {
    @ObservedObject var activity: SubagentActivityModel
    let selection: SubagentInspectionSelection
    let services: ServiceBundle
    var audioPlaybackAllowed = true
    var ownsDiscovery = true
    var activeRunId: String? = nil
    var activeDelegatedParent: (() -> String?)? = nil
    var parentTaskTitle: (RunDTO) -> String? = { _ in nil }

    private var workers: [Subagent] { selection.overviewWorkers(in: activity.activities) }

    private var discoveryScope: SubagentDiscoveryScope {
        let active = activity.activities.first {
            $0.parent.conversationId == selection.conversationId
                && ([.queued, .running].contains($0.parent.status)
                    || SubagentActivitySummary(activities: [$0], status: activity.statusLabel).activeCount > 0)
        }
        return SubagentDiscoveryScope(
            conversationId: selection.conversationId, activeRunId: active?.id ?? activeRunId)
    }

    @State private var isRetrying = false
    @State private var appliedFocus: String?
    @AccessibilityFocusState private var focusedWorkerId: String?

    var body: some View {
        ScrollViewReader { proxy in
            List {
                if workers.isEmpty {
                    if activity.error == nil {
                        if !activity.loadedConversationIDs.contains(selection.conversationId) {
                            ProgressView("Loading subagents…")
                                .frame(maxWidth: .infinity, minHeight: 120)
                                .listRowBackground(Color.clear)
                        } else {
                            ContentUnavailableView(
                                "No subagents yet", systemImage: "person.2",
                                description: Text(
                                    "Workers delegated in this conversation appear here. Each worker keeps its assignment history."))
                                .listRowBackground(Color.clear)
                        }
                    }
                }
                ForEach(workers) { worker in
                    Section {
                        NavigationLink {
                            SubagentWorkerView(
                                worker: worker, activityOwner: activity, services: services,
                                audioPlaybackAllowed: audioPlaybackAllowed,
                                activeDelegatedParent: activeDelegatedParent,
                                parentTaskTitle: parentTaskTitle,
                                focusedParentRunId: selection.focusedParent(for: worker, in: activity.activities))
                        } label: {
                            SubagentSummaryRow(
                                worker: worker, status: activity.statusLabel(for: worker), showsAssignment: true)
                        }.id(worker.id)
                            .accessibilityFocused($focusedWorkerId, equals: worker.id)
                            .accessibilityIdentifier("subagents.worker.\(worker.id)")
                    }
                }
                if let error = activity.error {
                    Section {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("Couldn’t refresh subagents", systemImage: "exclamationmark.circle")
                                .font(.headline)
                            Text(error)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Button("Try again") {
                                Task {
                                    isRetrying = true
                                    defer { isRetrying = false }
                                    await refresh()
                                }
                            }
                            .disabled(isRetrying)
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(16)
            .refreshable { await refresh() }
            .onChange(of: [selection.parentRunId, selection.workers(in: activity.activities).first?.id], initial: true) { _, _ in
                guard let parent = selection.parentRunId, appliedFocus != parent,
                    let worker = selection.workers(in: activity.activities).first else { return }
                appliedFocus = parent
                proxy.scrollTo(worker.id, anchor: .top)
                focusedWorkerId = worker.id
            }
            .tint(.primary)
            .navigationTitle("Subagents").navigationBarTitleDisplayMode(.inline)
            .task(id: discoveryScope) {
                if ownsDiscovery {
                    await activity.observe(scope: discoveryScope, parentRunId: selection.parentRunId)
                }
            }
        }
    }

    private func refresh() async {
        await activity.refresh(
            conversationId: selection.conversationId,
            includingParentRunId: selection.parentRunId)
    }
}
