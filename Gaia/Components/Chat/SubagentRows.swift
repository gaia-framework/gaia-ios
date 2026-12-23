import GaiaSDK
import SwiftUI

struct SubagentSummaryRow: View {
    let worker: Subagent
    let status: String
    var expanded = false
    var headingOnly = false
    var showsMetadata = true
    var showsAssignment = false
    var showsRetention = true
    @Environment(\.dynamicTypeSize) private var typeSize

    private var title: some View {
        Text(worker.displayName)
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(worker.displayName)
            .accessibilityIdentifier("subagents.name.\(worker.id)")
    }

    private var statusBadge: some View {
        Text(status)
            .font(.caption.weight(.medium))
            .foregroundStyle(["Failed", "Needs attention"].contains(status) ? Color.red : Color.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("Status: \(status)")
    }

    private var heading: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                title.fixedSize()
                Spacer(minLength: 0)
                statusBadge.fixedSize()
            }
            VStack(alignment: .leading, spacing: 8) {
                title
                statusBadge
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading
            if !headingOnly, showsAssignment || expanded,
                let assignment = [worker.task, worker.assignment]
                    .compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) })
                    .first(where: { !$0.isEmpty }),
                assignment != worker.displayName
            {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Task")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(SubagentPreview.formatted(assignment))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !headingOnly, showsRetention, let notice = worker.retentionNotice(status: status, compact: !expanded) {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if expanded && showsMetadata, let model = worker.model, !model.isEmpty {
                Text(model)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if expanded && showsMetadata, let date = SubagentDateLabel.date(worker.lastActivityAt ?? worker.createdAt) {
                Text(
                    "\(worker.lastActivityAt == nil ? "Created" : "Last active") \(date.formatted(date: .abbreviated, time: .shortened))"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if !headingOnly, let update = worker.latestUpdate,
                !update.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Latest update")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(SubagentPreview.formatted(update))
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(expanded || typeSize.isAccessibilitySize ? nil : 3)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(.vertical, 6)
    }
}

struct SubagentTaskRequestRow: View {
    let request: String
    let status: String
    var hasOriginalRequest = true
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DisclosureGroup(isExpanded: $isExpanded) {
                Text(request)
                    .font(.subheadline)
                    .textSelection(.enabled)
                    .padding(.top, 6)
            } label: {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        Text(hasOriginalRequest ? "Request" : "Parent task").font(.subheadline.weight(.semibold)).fixedSize()
                        Spacer(minLength: 0)
                        Text(status).font(.caption).foregroundStyle(.secondary).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(hasOriginalRequest ? "Request" : "Parent task").font(.subheadline.weight(.semibold))
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if !isExpanded {
                Text(request)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
        .tint(.secondary)
    }
}

struct SubagentStatusLabel: View {
    let status: String

    private var symbol: String {
        switch status {
        case "Needs approval", "Confirming decision": "hand.raised"
        case "Failed", "Needs attention": "exclamationmark.circle"
        case "Working", "Running": "circle.dotted"
        case "Queued": "clock"
        case "Paused for budget", "Paused for recovery": "pause.circle"
        case "Waiting": "hourglass"
        case "Stopping", "Closing": "circle.dotted"
        case "Completed": "checkmark.circle"
        case "Closed", "Cancelled", "Stopped": "stop.circle"
        default: "circle"
        }
    }

    var body: some View {
        Label(status, systemImage: symbol)
            .labelStyle(.titleAndIcon)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(["Failed", "Needs attention"].contains(status) ? Color.red : Color.primary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(status)
    }
}

struct SubagentIdentityRow: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(.caption.monospaced())
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

struct SubagentProgressReportRow: View {
    let report: SubagentProgressReport

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let date = SubagentDateLabel.date(report.createdAt) {
                Text(date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(report.message).textSelection(.enabled)
            DisclosureGroup("Report details") {
                VStack(alignment: .leading, spacing: 8) {
                    SubagentIdentityRow(title: "Parent Run", value: report.parentRunId)
                    SubagentIdentityRow(title: "Child Run", value: report.childRunId)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.subheadline)
        }
        .padding(.vertical, 4)
    }
}

struct SubagentRunHeader: View {
    let run: RunDTO
    var number: Int? = nil
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        layout {
            if let number { Text("Run \(number)").font(.headline) }
            if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
            SubagentStatusLabel(status: RunStatusPresentation.label(for: run))
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct SubagentRunHistoryRow: View {
    let assignment: SubagentAssignment
    let parentTitle: String?
    let services: ServiceBundle
    let audioPlaybackAllowed: Bool
    var number: Int? = nil
    private var run: RunDTO { assignment.run }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SubagentRunHeader(run: run, number: number)
            if let parentTitle {
                Text("Parent task: \(parentTitle)").font(.subheadline)
                    .accessibilityIdentifier("subagents.assignment.parent.\(run.id)")
            } else {
                Text("Parent task context unavailable").font(.caption).foregroundStyle(.secondary)
            }
            if let date = SubagentDateLabel.date(run.createdAt) {
                Text(date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let error = run.errorMessage { Text(error).foregroundStyle(.red) }
            Text("Instruction").font(.caption).foregroundStyle(.secondary)
            message(assignment.instruction, unavailable: "Original instruction unavailable")
                .accessibilityIdentifier("subagents.assignment.instruction.\(run.id)")
            Text("Result").font(.caption).foregroundStyle(.secondary)
            message(assignment.result, unavailable: [.queued, .running].contains(run.status)
                ? "Result not available yet" : "Original result unavailable")
                .accessibilityIdentifier("subagents.assignment.result.\(run.id)")
            DisclosureGroup("Run details") {
                VStack(alignment: .leading, spacing: 8) {
                    SubagentIdentityRow(title: "Run ID", value: run.id)
                    if let parentRunId = run.parentRunId {
                        SubagentIdentityRow(title: "Requesting parent Run", value: parentRunId)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.subheadline)
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("subagents.assignment.\(run.id)")
    }

    @ViewBuilder private func message(_ content: [MessageContentItem]?, unavailable: String) -> some View {
        if let content {
            if !content.contains(where: { !($0.text ?? "").isEmpty || ($0.mediaId != nil
                && ["image", "audio", "video", "document", "file"].contains($0.type)) }) {
                Text("No text or media in original message").foregroundStyle(.secondary)
            }
            ForEach(Array(content.enumerated()), id: \.offset) { _, item in
                if let text = item.text, !text.isEmpty {
                    Text(SubagentPreview.formatted(text)).textSelection(.enabled)
                }
                if let id = item.mediaId,
                    ["image", "audio", "video", "document", "file"].contains(item.type) {
                    NavigationLink(item.fileName ?? "\(item.type.capitalized) artifact") {
                        MediaLibraryView(services: services, initialMediaId: id)
                    }.disabled(!audioPlaybackAllowed && (item.type == "audio" || item.type == "video"))
                }
            }
        } else {
            Text(unavailable).foregroundStyle(.secondary)
        }
    }
}

enum SubagentDateLabel {
    static func date(_ value: String?) -> Date? {
        RunStatusPresentation.timestamp(value)
    }
}


struct SubagentAssignmentCard: View {
    let assignment: SubagentAssignment
    @Environment(\.dynamicTypeSize) private var typeSize
    private var tone: Color {
        switch SubagentAssignmentStatus.tone(assignment.run) {
        case "success": return .green
        case "danger": return .red
        case "warning": return .orange
        case "info": return .blue
        default: return .secondary
        }
    }
    private func preview(_ content: [MessageContentItem]?, fallback: String) -> AttributedString {
        let text = SubagentAssignment.previewText(content)
        return text.isEmpty ? AttributedString(fallback) : SubagentPreview.formatted(text)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) { title; Spacer(minLength: 8); status }
                VStack(alignment: .leading, spacing: 8) { title; status }
            }
            Text(preview(assignment.result, fallback: assignment.result == nil ? SubagentAssignmentStatus.outcome(assignment.run) : "Result includes media or tool output."))
                .font(.subheadline).lineLimit(typeSize.isAccessibilitySize ? nil : 2).foregroundStyle(.secondary)
            if let date = SubagentDateLabel.date(assignment.run.createdAt) {
                Text(date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            }
            Text("Duration · " + RunStatusPresentation.duration(for: assignment.run, now: .now))
                .font(.caption).foregroundStyle(.secondary)
            Label("View activity", systemImage: "arrow.right").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
        .contentShape(Rectangle())
    }
    private var title: some View {
        Text(preview(assignment.instruction, fallback: "Original instruction unavailable"))
            .font(.subheadline.weight(.semibold)).lineLimit(typeSize.isAccessibilitySize ? nil : 2).foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
    }
    private var status: some View {
        Text(SubagentAssignmentStatus.label(assignment.run)).font(.caption.weight(.semibold))
            .foregroundStyle(.primary).padding(.horizontal, 9).padding(.vertical, 4)
            .background(tone.opacity(0.18), in: Capsule())
    }
}
