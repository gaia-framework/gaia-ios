import GaiaSDK
import SwiftUI

/// The saved result stays visible even after the owner clears its attention badge.
public struct CodeFailureRecovery: View {
    private let item: CodeSession
    private let api: CodeSessionsClient
    private let catalog: CodeCapabilities
    @ObservedObject private var organization: CodeOrganizationViewModel
    private let changes: (() -> Void)?
    private let followUp: (() -> Void)?
    private let retry: (() -> Void)?
    @AccessibilityFocusState private var focused: Bool

    public init(_ item: CodeSession, api: CodeSessionsClient, catalog: CodeCapabilities,
                organization: CodeOrganizationViewModel, changes: (() -> Void)? = nil,
                followUp: (() -> Void)? = nil, retry: (() -> Void)? = nil) {
        self.item = item
        self.api = api
        self.catalog = catalog
        self.organization = organization
        self.changes = changes
        self.followUp = followUp
        self.retry = retry
    }

    public var body: some View {
        if catalog.failureRecovery == true, let issue = item.currentFailure {
            VStack(alignment: .leading, spacing: 6) {
                Label(Self.title(issue, saved: item.hasSavedChanges), systemImage: "exclamationmark.triangle")
                    .font(.headline).accessibilityFocused($focused)
                if let guidance = guidance(issue) {
                    Text(guidance).font(.callout).foregroundStyle(.secondary)
                }
                if let changes, item.hasSavedChanges, catalog.canReview {
                    Button("View changes", systemImage: "doc.text.magnifyingglass", action: changes)
                }
                if let retry {
                    Button(item.state == "failed" ? "Retry check" : "Rerun checks",
                           systemImage: "arrow.clockwise", action: retry)
                        .accessibilityHint("Review the configured check. No previous instructions will run again.")
                        .accessibilityIdentifier("code.retryCheck")
                }
                if let followUp, item.canContinue, catalog.canCreate, item.queuedPrompt?.isEmpty != false {
                    Button("Continue", systemImage: "arrow.turn.up.right", action: followUp)
                        .accessibilityHint("Focus the composer to add new instructions to this session.")
                        .accessibilityIdentifier("code.continueFailed")
                }
                if catalog.projects == true {
                    management(issue)
                }
            }
            #if os(iOS)
            .buttonStyle(RecoveryActionStyle())
            #else
            .buttonStyle(.borderless)
            #endif
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    static func title(_ issue: CodeSession.Failure, saved: Bool) -> String {
        switch (issue.phase, issue.outcome) {
        case ("verification", "incomplete"):
            saved ? "Changes saved. Verification didn’t complete." : "Verification didn’t complete."
        case ("verification", "failed"): "Workspace checks failed."
        case ("verification", "unconfigured"): "No check configured."
        case ("verification", _): "Verification outcome unknown."
        case ("setup", _): "Workspace setup failed."
        default: "Task execution failed."
        }
    }

    private func guidance(_ issue: CodeSession.Failure) -> String? {
        if issue.outcome == "unknown" {
            return "Check the last operation and the workspace before deciding what to do next."
        }
        if !item.canContinue {
            return "Check access and the original checkout. A new task uses a separate workspace."
        }
        if item.checkConfigured == false && issue.outcome != "unconfigured" { return "No check configured." }
        if issue.phase == "verification", issue.outcome == "incomplete", retry == nil {
            return "Reconnect and refresh to check permissions and the saved revision before retrying."
        }
        return nil
    }

    @ViewBuilder private func management(_ issue: CodeSession.Failure) -> some View {
        if let state = organization.state {
            let assignment = state.items.first { $0.sessionId.utf8.elementsEqual(item.id.utf8) }
            let acknowledged = item.acknowledged(in: assignment)
            let archived = assignment?.archives(item) == true
            Divider()
            Button(acknowledged ? "Undo acknowledgment" : "Acknowledge failure",
                   systemImage: acknowledged ? "bell" : "bell.slash") {
                Task {
                    await organization.apply(.acknowledgeFailure(
                        session: item.id, failureId: issue.id, acknowledged: !acknowledged
                    ), api: api, version: state.version)
                    focused = true
                }
            }
            .accessibilityIdentifier("code.acknowledgeFailure")
            .disabled(organization.busy)
            let summary = archived ? "Clear this alert without restoring the task."
                : "Clear this alert and keep the task in Recent. The failure stays in history."
            Text(acknowledged ? "Alert cleared. The failure stays in history." : summary)
                .font(.footnote).foregroundStyle(.secondary)
            if catalog.archive == true {
                Button(archived ? "Restore to Recent" : "Archive",
                       systemImage: archived ? "tray.and.arrow.up" : "archivebox") {
                    Task {
                        await organization.apply(.archive(session: item.id, sessionVersion: item.version,
                                                          archived: !archived), api: api, version: state.version)
                        focused = true
                    }
                }.disabled(organization.busy)
            }
        }
        if let failure = organization.failure {
            Text(failure).font(.callout)
            Button("Reload projects") { Task { await organization.load(api: api) } }
        }
    }
}

#if os(iOS)
/// Give each independent action a complete touch target inside a single list row.
private struct RecoveryActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.tint)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .opacity(enabled && !configuration.isPressed ? 1 : 0.5)
    }
}
#endif
