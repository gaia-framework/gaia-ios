import GaiaSDK
import SwiftUI

struct ToolApprovalCard: View {
    let approval: PendingRunApproval
    let decisionInFlight: RunApprovalDecisionInFlight?
    let onApprove: (() -> Void)?
    let onReject: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.mailTrackingService) private var mailTrackingService
    @State private var verifiedSchedules = Set<VerifiedMailSchedule>()
    @State private var isShowingCompletedCalls = false

    private var completedToolCalls: [RunApprovalCompletedToolCall] {
        approval.completedToolCalls ?? []
    }

    private var singleWorkspaceCall: RunApprovalGatedToolCall? {
        guard approval.gatedToolCalls.count == 1, let call = approval.gatedToolCalls.first,
              call.requiresFullIntegrationPreview, approval.approvalPreviewError == nil else { return nil }
        return call
    }

    private var approveLabel: String {
        if decisionInFlight == .approving { return "Approving…" }
        return approval.mailTrackingButtonTitle ?? singleWorkspaceCall?.workspaceActionTitle ?? "Approve"
    }

    private var rejectLabel: String {
        decisionInFlight == .rejecting ? "Rejecting…" : (singleWorkspaceCall?.isInvitationResponse == true ? "Skip request" : "Reject")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "hand.raised.circle.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(Color.orange)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Approval required")
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.primary)

                        Text(approval.summary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                    }

                    Spacer(minLength: 0)
                }

                if approval.gatedToolCalls.count > 1 || !completedToolCalls.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { approvalCounts }
                            .fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 8) { approvalCounts }
                    }
                }
            }

            if let error = approval.envelopeError {
                Text(error)
                    .font(.subheadline)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 12) {
                ForEach(approval.gatedToolCalls) { toolCall in
                    GatedToolCallCardView(approvalID: approval.approvalRequestId, toolCall: toolCall,
                                          borderColor: Color.orange.opacity(0.35))
                }
            }

            if !completedToolCalls.isEmpty {
                DisclosureGroup(isExpanded: $isShowingCompletedCalls) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(completedToolCalls) { toolCall in
                            CompletedToolCallCardView(
                                toolCall: toolCall,
                                openByDefault: false,
                                borderColor: Color(uiColor: .separator).opacity(0.35)
                            )
                        }
                    }
                    .padding(.top, 10)
                } label: {
                    HStack(spacing: 8) {
                        Text("Completed tool calls")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)

                        Text("\(completedToolCalls.count)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Color(uiColor: .secondarySystemFill))
                            )
                    }
                }
            }

            if let onApprove, let onReject {
                ApprovalAdaptiveRow(forceVertical: dynamicTypeSize.isAccessibilitySize) {
                    Button(action: onReject) {
                        Text(rejectLabel)
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.bordered)
                    .tint(.secondary)
                    .disabled(decisionInFlight != nil)

                    Button {
                        guard approval.canApprove(verified: verifiedSchedules, service: mailTrackingService) else { return }
                        onApprove()
                    } label: {
                        HStack(spacing: 8) {
                            if decisionInFlight == .approving {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(Color(uiColor: .systemBackground))
                            }

                            Text(approveLabel)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color(uiColor: .systemBackground))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.primary)
                    .disabled(decisionInFlight != nil || !approval.canApprove(verified: verifiedSchedules, service: mailTrackingService))
                }
            }
        }
        // A streamed replacement must discard the previous request’s pressed buttons and preview.
        .id(approval.approvalRequestId)
        .onPreferenceChange(VerifiedMailSchedules.self) { verifiedSchedules = $0 }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.orange.opacity(0.2), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var approvalCounts: some View {
        metadataBadge(text: "\(approval.gatedToolCalls.count) to review", systemImage: "lock.shield")
        if !completedToolCalls.isEmpty {
            metadataBadge(text: "\(completedToolCalls.count) completed", systemImage: "checkmark.circle")
        }
    }

    private func metadataBadge(text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(Color(uiColor: .secondarySystemFill))
            )
    }
}

private struct GatedToolCallCardView: View {
    let approvalID: String
    let toolCall: RunApprovalGatedToolCall
    let borderColor: Color

    @State private var isExpanded = true

    private var displayArguments: RunApprovalDisplayArguments? { toolCall.argumentsForReview }

    private var compactArguments: Bool {
        !toolCall.requiresFullIntegrationPreview && argumentCount > 5
    }

    private var argumentCount: Int {
        guard let displayArguments else {
            return 0
        }

        if let objectValue = displayArguments.value.objectValue {
            return objectValue.count
        }

        return 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    toolIcon

                    VStack(alignment: .leading, spacing: 8) {
                        ToolInvocationHeading(title: reviewTitle, isExpanded: isExpanded) {
                            if !toolCall.requiresFullIntegrationPreview, let formattedCategory {
                                Text(formattedCategory)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 4)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(Color(uiColor: .secondarySystemFill))
                                    )
                            }
                        }

                        if !toolCall.requiresFullIntegrationPreview {
                            Text(toolCall.summary)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                                .lineLimit(isExpanded ? nil : 3)
                        }

                        if !toolCall.requiresFullIntegrationPreview {
                            HStack(spacing: 8) {
                                if argumentCount > 0 {
                                    Label("\(argumentCount) arg\(argumentCount == 1 ? "" : "s")", systemImage: "slider.horizontal.3")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: true, vertical: true)
                                }

                                if let toolArgumentsHash = toolCall.toolArgumentsHash, !toolArgumentsHash.isEmpty {
                                    Text(toolArgumentsHash)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                        }
                    }
                    .layoutPriority(1)

                    Spacer(minLength: 0)

                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                if toolCall.requiresFullIntegrationPreview {
                    if let displayArguments {
                        WorkspaceApprovalPreview(approvalID: approvalID, call: toolCall, arguments: displayArguments)
                            .padding([.horizontal, .bottom], 12)
                    } else if let error = toolCall.approvalPreviewError {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .padding([.horizontal, .bottom], 12)
                    }
                } else if let error = toolCall.approvalPreviewError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red).padding([.horizontal, .bottom], 12)
                } else if let displayArguments {
                    ApprovalArgumentsView(
                        displayArguments: displayArguments,
                        maxVisibleRows: compactArguments ? 5 : nil,
                        showFullValues: toolCall.isMCPInvocation,
                        preferredKeyOrder: toolCall.isMCPInvocation ? ["id", "name", "arguments"] : [],
                        labels: toolCall.isMCPInvocation ? ["id": "Connection", "name": "Tool", "arguments": "Arguments"] : [:]
                    )
                    .padding([.horizontal, .bottom], 12)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(uiColor: .systemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(borderColor, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 8, x: 0, y: 3)
    }

    private var toolIcon: some View {
        ZStack {
            Circle()
                .fill(Color(uiColor: .tertiarySystemFill).opacity(0.9))
                .frame(width: 34, height: 34)

            Image(systemName: iconName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
        }
    }

    private var reviewTitle: String { toolCall.workspaceActionTitle ?? toolCall.toolName }

    private var formattedCategory: String? {
        guard let category = toolCall.approvalCategory, !category.isEmpty else {
            return nil
        }

        return category.replacingOccurrences(of: "_", with: " ").capitalized
    }

    private var iconName: String {
        if toolCall.isMailTracking { return "clock" }
        if toolCall.calendarReview != nil { return "calendar" }
        if toolCall.requiresFullIntegrationPreview { return "envelope" }
        guard let category = toolCall.approvalCategory?.lowercased() else {
            return "gearshape.2.fill"
        }

        switch category {
        case let value where value.contains("approval"):
            return "checkmark.shield.fill"
        case let value where value.contains("security"):
            return "lock.fill"
        case let value where value.contains("account"):
            return "person.crop.circle.fill"
        case let value where value.contains("integration"):
            return "link.circle.fill"
        default:
            return "gearshape.2.fill"
        }
    }
}

private struct CompletedToolCallCardView: View {
    let toolCall: RunApprovalCompletedToolCall
    let openByDefault: Bool
    let borderColor: Color

    @State private var isExpanded: Bool
    @State private var isShowingArguments: Bool
    @State private var isShowingPreview = false

    init(toolCall: RunApprovalCompletedToolCall, openByDefault: Bool, borderColor: Color) {
        self.toolCall = toolCall
        self.openByDefault = openByDefault
        self.borderColor = borderColor
        _isExpanded = State(initialValue: openByDefault)
        _isShowingArguments = State(initialValue: openByDefault)
    }

    private var displayArguments: RunApprovalDisplayArguments? {
        if let displayArguments = toolCall.displayArguments {
            return displayArguments
        }

        if let requestedPayloadPreview = toolCall.requestedPayloadPreview {
            return RunApprovalDisplayArguments(value: requestedPayloadPreview, redactions: [], collapsed: [])
        }

        return nil
    }

    private var argumentCount: Int {
        guard let displayArguments else {
            return 0
        }

        if let objectValue = displayArguments.value.objectValue {
            return objectValue.count
        }

        return 1
    }

    private var resultValue: JSONValue? {
        toolCall.errorPreview ?? toolCall.outputPreview
    }

    private var resultTitle: String {
        toolCall.errorPreview != nil ? "Error preview" : "Result preview"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(toolCall.toolName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)
                            .truncationMode(.middle)

                        Text(statusSubtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .lineLimit(isExpanded ? nil : 2)

                        HStack(spacing: 8) {
                            if argumentCount > 0 {
                                Label("\(argumentCount) arg\(argumentCount == 1 ? "" : "s")", systemImage: "slider.horizontal.3")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }

                            Text(statusLabel)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(statusColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(statusColor.opacity(0.12))
                                )
                        }
                    }

                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 12) {
                    if let displayArguments {
                        DisclosureGroup(isExpanded: $isShowingArguments) {
                            ApprovalArgumentsView(
                                displayArguments: displayArguments,
                                maxVisibleRows: 5
                            )
                            .padding(.top, 10)
                        } label: {
                            HStack(spacing: 8) {
                                Text("Arguments used")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)

                                Text("\(argumentCount)")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(Color(uiColor: .secondarySystemFill))
                                    )

                                Spacer(minLength: 0)
                            }
                        }
                    }

                    if let resultValue {
                        DisclosureGroup(isExpanded: $isShowingPreview) {
                            ScrollView(.horizontal, showsIndicators: false) {
                                Text(resultValue.prettyPrintedDescription ?? resultValue.inlineDescription)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(12)
                            }
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(Color(uiColor: .tertiarySystemBackground).opacity(0.92))
                            )
                            .padding(.top, 10)
                        } label: {
                            Text(resultTitle)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(uiColor: .systemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(borderColor, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.12), radius: 7, x: 0, y: 3)
    }

    private var statusLabel: String {
        switch toolCall.executionStatus {
        case .succeeded:
            return "Completed"
        case .failed:
            return "Failed"
        case .skipped:
            return "Skipped"
        }
    }

    private var statusColor: Color {
        switch toolCall.executionStatus {
        case .succeeded:
            return .green
        case .failed:
            return .red
        case .skipped:
            return .secondary
        }
    }

    private var statusSubtitle: String {
        switch toolCall.executionStatus {
        case .succeeded:
            return "This tool call already completed. The assistant will use its stored result after your decision."
        case .failed:
            return "This tool call failed before approval. The assistant will receive the stored error after your decision."
        case .skipped:
            return "This call was skipped and its terminal status is stored."
        }
    }
}

/// Preserves the wire name; only moves the badge when the title needs more room.
struct ToolInvocationHeading<Badge: View>: View {
    let title: String
    var isExpanded = false
    @ViewBuilder let badge: Badge
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var name: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .multilineTextAlignment(.leading)
    }

    var body: some View {
        ApprovalAdaptiveRow(contentSizedColumns: true, spacing: 8) {
            name
                .lineLimit(isExpanded || dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 0) { badge }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A pair of equal-width actions, or a label/value pair, that stacks before squeezing content.
/// Layout keeps the same controls and disclosure state when the available width changes.
struct ApprovalAdaptiveRow: Layout {
    var forceVertical = false
    var firstColumnWidth: CGFloat? = nil
    var contentSizedColumns = false
    var spacing: CGFloat = 10

    private func arrangement(width: CGFloat, subviews: Subviews) -> (vertical: Bool, widths: [CGFloat], sizes: [CGSize]) {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }
        let requiredWidth: CGFloat
        if let firstColumnWidth {
            requiredWidth = max(firstColumnWidth, ideal[0]) + spacing + 120
        } else if contentSizedColumns {
            requiredWidth = ideal.reduce(0, +) + spacing
        } else {
            requiredWidth = (ideal.max() ?? 0) * 2 + spacing
        }
        let vertical = forceVertical || width < requiredWidth
        let widths: [CGFloat]
        if vertical {
            widths = [width, width]
        } else if let firstColumnWidth {
            widths = [firstColumnWidth, max(0, width - firstColumnWidth - spacing)]
        } else if contentSizedColumns {
            widths = [max(0, width - ideal[1] - spacing), ideal[1]]
        } else {
            widths = Array(repeating: max(0, (width - spacing) / 2), count: 2)
        }
        let sizes = zip(subviews, widths).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)) }
        return (vertical, widths, sizes)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let idealWidth = subviews.map { $0.sizeThatFits(.unspecified).width }.reduce(0, +) + spacing
        let proposedWidth = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let width = max(0, proposedWidth ?? idealWidth)
        let result = arrangement(width: width, subviews: subviews)
        let height = result.vertical ? result.sizes.map(\.height).reduce(0, +) + spacing : result.sizes.map(\.height).max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let result = arrangement(width: bounds.width, subviews: subviews)
        for index in 0..<2 {
            let x = bounds.minX + (index == 1 && !result.vertical ? result.widths[0] + spacing : 0)
            let y = bounds.minY + (index == 1 && result.vertical ? result.sizes[0].height + spacing : 0)
            subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                 proposal: ProposedViewSize(width: result.widths[index], height: result.sizes[index].height))
        }
    }
}

private extension RunApprovalGatedToolCall {
    var isInvitationResponse: Bool {
        toolName == "google_calendar_respond" || toolName == "microsoft_calendar_respond"
    }

    var workspaceActionTitle: String? {
        switch toolName {
        case "gmail_send": return "Send with Gmail"
        case "outlook_send": return "Send with Outlook"
        case "schedule_mail_briefing": return "Schedule an inbox briefing"
        case "track_mail_reply": return "Track a reply"
        case "cancel_mail_tracking": return "Stop mail tracking"
        case "google_calendar_create", "microsoft_calendar_create": return "Create event"
        case "google_calendar_update", "microsoft_calendar_update": return "Update event"
        case "google_calendar_cancel", "microsoft_calendar_cancel":
            let attendees = requestedPayloadPreview?.objectValue?["before"]?.objectValue?["attendees"]?.arrayValue
            return attendees?.isEmpty == true ? "Delete appointment" : "Cancel meeting"
        case "google_calendar_respond", "microsoft_calendar_respond":
            switch requestedPayloadPreview?.objectValue?["changes"]?.objectValue?["responseStatus"]?.stringValue {
            case "accepted": return "Accept invitation"
            case "declined": return "Decline invitation"
            case "tentative": return "Reply tentatively"
            default: return "Respond to invitation"
            }
        default: return nil
        }
    }
}
