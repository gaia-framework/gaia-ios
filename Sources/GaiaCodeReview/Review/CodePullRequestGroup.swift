import GaiaSDK
import SwiftUI

/// Read-only comparison. Open the individual task for hosted checks and actions.
public struct CodePullRequestGroup: View {
    private let session: CodeSession
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(session: CodeSession) {
        self.session = session
    }

    public var body: some View {
        if let url = session.githubPullRequestURL {
            VStack(alignment: .leading, spacing: 0) {
                summary(number: url.lastPathComponent)
                if expanded {
                    VStack(alignment: .leading, spacing: 12) {
                        Divider()
                        PublicationStatus(session: session, paired: true)
                    }
                    .padding(.top, 6)
                }
            }
        }
    }

    private var state: String {
        if session.mergedSha != nil { return "Merged" }
        return session.pullRequestReady == true ? "Ready for review" : "Draft"
    }

    private func summary(number: String) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { expanded.toggle() }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.branch")
                    .foregroundStyle(.tint)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Text("PR #\(number)").fontWeight(.semibold)
                        Spacer(minLength: 0)
                        Text(state).foregroundStyle(.secondary)
                        if let sha = session.pushed, !expanded {
                            Text(verbatim: String(sha.prefix(8))).font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing: 8) {
                        Text("PR #\(number)").fontWeight(.semibold)
                        Spacer(minLength: 0)
                        Text(state).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("PR #\(number)").fontWeight(.semibold)
                        Text(state).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: buttonHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Pull request #\(number), \(state)")
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
        .accessibilityHint(expanded ? "Hides pull request details." : "Shows pull request details.")
        .accessibilityIdentifier("code.review.pullRequest")
    }

    private var buttonHeight: CGFloat {
        #if os(macOS)
            28
        #else
            44
        #endif
    }
}
