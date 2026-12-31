import GaiaSDK
import SwiftUI

/// Shared by connected review, linked tasks and imported snapshots. GitHub
/// results for a pushed commit have a separate section and data source.
public struct ReviewCheckResults: View {
    public enum Context {
        case current(canRerun: Bool)
        case changed
        case saved
        case imported
    }

    private let review: CodeSession.Review
    private let context: Context

    public init(_ review: CodeSession.Review, context: Context) {
        self.review = review
        self.context = context
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch context {
            case .changed:
                Label("No results for the changed files", systemImage: "arrow.clockwise.circle")
                    .font(.headline)
                Text("Only the earlier revision is shown here. Rerun checks on the current worktree.")
                    .font(.callout)
            case .imported:
                Text("Imported results · Unverified").font(.caption)
            case .saved:
                Text("Saved results · Current files unverified").font(.caption)
            case .current: EmptyView()
            }
            if case .changed = context {
                Text("Earlier revision").font(.caption.weight(.medium))
            } else {
                status.font(.headline)
            }
            Text("Revision \(review.revision.prefix(12))").font(.caption.monospaced()).foregroundStyle(Color.primary.opacity(0.72))
            if case .current(let canRerun) = context {
                if let guidance = guidance(canRerun) { Text(guidance).font(.callout) }
                if review.truncated {
                    Label(
                        "The diff is incomplete. Review the full changes before publishing.",
                        systemImage: "exclamationmark.triangle"
                    ).font(.callout)
                }
            }
            ForEach(review.checks.indices, id: \.self) { index in
                let check = review.checks[index]
                DisclosureGroup {
                    let output = check.output ?? ""
                    Text(verbatim: output.isEmpty ? "No output was recorded for this check." : output)
                        .font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: check.name).font(.callout.weight(.medium))
                        Text("\(label(for: check)) · View output").font(.caption)
                    }
                }
            }
        }
        .id(review.revision)
    }

    private func label(for check: CodeSession.Check) -> String {
        switch check.status {
        case "passed": "Passed"
        case "failed": "Failed"
        default: "Incomplete"
        }
    }

    @ViewBuilder private var status: some View {
        switch review.checkStatus {
        case .noResults:
            Label("No check results", systemImage: "minus.circle").foregroundStyle(.secondary)
        case .passed:
            checkLabel("Checks passed", icon: "checkmark.circle.fill", color: .green)
        case .failed:
            checkLabel("Checks failed", icon: "xmark.circle.fill", color: .red)
        case .incomplete:
            checkLabel("Checks incomplete", icon: "questionmark.circle.fill", color: .orange)
        }
    }

    private func checkLabel(_ title: LocalizedStringKey, icon: String, color: Color) -> some View {
        Label { Text(title).foregroundStyle(Color.primary) } icon: {
            Image(systemName: icon).foregroundStyle(color)
        }
    }

    private func guidance(_ canRerun: Bool) -> String? {
        let total = review.checks.count
        switch review.checkStatus {
        case .noResults:
            return canRerun
                ? "No test result was recorded for this revision. Run checks to test these changes."
                : "No test result was recorded for this revision. Ask someone with check access to run them."
        case .passed:
            return nil
        case .failed:
            let failed = review.checks.filter { $0.status == "failed" }.count
            let count = total == 1 ? "The check failed." : "\(failed) of \(total) checks failed."
            return count
                + (canRerun
                    ? " View the output, fix the issue and rerun checks." : " View the output to see what failed.")
        case .incomplete:
            return canRerun
                ? "Some checks have no final result. Inspect the output and rerun checks."
                : "Some checks have no final result. Inspect the output or refresh the task."
        }
    }
}
