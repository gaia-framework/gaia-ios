import GaiaSDK
import SwiftUI

enum ReleaseOperation: String, CaseIterable {
    case branch, applyPatch = "apply-patch", merge, tag, draftRelease = "draft-release", dispatch, publish, rerun

    var title: String {
        switch self {
        case .branch: return "Create release branch"
        case .applyPatch: return "Apply prepared patch"
        case .merge: return "Merge pull request"
        case .tag: return "Create Git tag"
        case .draftRelease: return "Prepare draft release"
        case .publish: return "Publish GitHub release"
        case .dispatch: return "Start GitHub Actions workflow"
        case .rerun: return "Rerun failed GitHub Actions jobs"
        }
    }

    var example: String {
        switch self {
        case .branch: return "branch org/repo SHA release/1.2.3"
        case .applyPatch: return "apply-patch org/repo ASSIGNMENT_ID STEP gaia/update-sdk"
        case .merge: return "merge org/repo#42 HEAD_SHA main BASE_SHA"
        case .tag: return "tag org/repo v1.2.3 @1"
        case .draftRelease: return "draft-release org/repo v1.2.3 @1"
        case .publish: return "publish org/repo DRAFT_ID v1.2.3 SHA"
        case .dispatch: return "dispatch org/repo WORKFLOW_ID v1.2.3 SHA"
        case .rerun: return "rerun org/repo RUN_ID ATTEMPT SHA"
        }
    }

    var risk: String {
        switch self {
        case .branch: return "Creates a visible branch at this commit and may start workflows."
        case .applyPatch: return "Writes the prepared changes to a new branch and may start workflows."
        case .merge: return "Changes the target branch and may trigger publication or deployment."
        case .tag: return "Creates a visible tag at the verified merge commit. Tag workflows may publish or deploy."
        case .draftRelease: return "Creates a GitHub draft for this tag. Collaborators with write access can see it."
        case .publish: return "Makes this draft release and its assets visible to everyone with repository access."
        case .dispatch: return "Uses the workflow defaults at this tag. It may publish or deploy."
        case .rerun: return "Consumes Actions minutes and may repeat external changes."
        }
    }
}

/// Repository approvals need a scrollable review. A system alert can hide the target or truncate a diff.
struct ReleaseReview: View {
    let decision: DelegationReviewModel.Decision
    let destination: String
    let checking: Bool
    let canConfirm: Bool
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var acknowledged = false

    private var steps: [Delegation.Step] {
        decision.command == .approve ? [decision.value.nextStep].compactMap { $0 } : decision.value.steps
    }

    private var count: Int { steps.filter(\.changesRepository).count }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(verbatim: decision.value.objective).font(.headline)
                    Text(decision.explanation)
                    LabeledContent("Revision", value: String(decision.value.item.revision))
                    if let limit = decision.value.changeLimit {
                        LabeledContent("Assignment changes", value: "\(decision.value.changesUsed ?? 0) of \(limit) used")
                        if decision.command == .authorize, limit < count {
                            Text("The plan pauses before exceeding this limit. Only the first \(limit) changes can run.")
                                .font(.footnote.weight(.medium))
                        }
                    }
                    LabeledContent("Expires", value: InsightClock.display(decision.value.expiresAt))
                } header: {
                    Text(verbatim: destination)
                }
                Section {
                    if !ReleasePlan(decision.value.steps.map(\.label)).outputs.isEmpty {
                        Label("References such as @1 use the verified result of that numbered step in the same repository.",
                              systemImage: "link").font(.footnote)
                    }
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        details(step, position: index + 1)
                    }
                } header: {
                    Text(count == 1 ? "1 repository change" : "\(count) repository changes")
                }
                Section {
                    if checking {
                        ProgressView("Checking assignment…")
                    } else if !canConfirm {
                        Label("Approval is unavailable. Close this review and check the latest assignment.",
                              systemImage: "lock")
                    }
                    Toggle("I reviewed the targets and changes", isOn: $acknowledged)
                        .disabled(!canConfirm)
                        .accessibilityIdentifier("activity.reviewedTargets")
                    Button(role: .destructive) {
                        guard acknowledged, canConfirm else { return }
                        confirm()
                    } label: {
                        Text(decision.title).fontWeight(.semibold)
                    }
                    .disabled(!acknowledged || !canConfirm)
                    .accessibilityIdentifier("activity.commitDecision")
                } footer: {
                    Text("Stopping the assignment can’t undo a completed change.")
                }
            }
            .gaiaReadableListContent()
            .onChange(of: !checking && !canConfirm) { _, unavailable in
                if unavailable { acknowledged = false }
            }
            .navigationTitle("Review release")
            .navigationBarTitleDisplayMode(.inline)
            .privacySensitive()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func details(_ step: Delegation.Step, position: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                let number = decision.command == .approve ? "" : "\(position). "
                Text(verbatim: number + step.readableLabel).font(.headline)
            } icon: {
                Image(systemName: step.changesRepository ? "arrow.up.right.square" : "checkmark.shield")
            }
            Text(verbatim: step.label)
                .font(.footnote.monospaced()).textSelection(.enabled)
            if !step.repeatsWaitTime {
                Text(verbatim: step.detail).font(.subheadline)
            }
            if decision.command == .authorize, step.changesRepository {
                let warning = ReleaseOperation(rawValue: step.kind)?.risk
                    ?? "Opens a draft pull request visible to people with repository access."
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
            }
            if let patch = step.proposedPatch {
                PrivatePatchReview(patch: patch, title: "Review proposed patch")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
    }
}
