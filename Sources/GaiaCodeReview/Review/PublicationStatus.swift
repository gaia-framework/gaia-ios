import GaiaSDK
import SwiftUI

struct PublicationStatus: View {
    let session: CodeSession
    let paired: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let destination = session.destination {
                Text(verbatim: destination).font(.callout.weight(.medium)).textSelection(.enabled)
            }
            pullRequest
            if let sha = session.commitSha {
                commit(sha, label: sha == session.pushed ? "Pushed commit" : "Local commit")
            }
            if let sha = session.mergedSha {
                if sha != session.commitSha { commit(sha, label: "Merged commit") }
                Text("Start a new session to publish more changes.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if needsAssistant {
                Label("Confirm GitHub publication in GAIA Assistant.", systemImage: "lock")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func commit(_ sha: String, label: String) -> some View {
        LabeledContent(label) {
            HStack(spacing: 4) {
                Text(verbatim: String(sha.prefix(10)))
                    .monospaced().help(sha).accessibilityLabel(Text(verbatim: sha))
                CodeCopyButton(text: sha, title: "Copy full commit ID").buttonStyle(.borderless)
            }
        }
        .font(.callout).foregroundStyle(.secondary)
    }

    private var needsAssistant: Bool {
        paired && session.github == true && session.commitSha != nil
            && session.githubActions?.isEmpty != false && session.pullRequest == nil
    }

    @ViewBuilder private var pullRequest: some View {
        if let url = session.githubPullRequestURL {
            Link(destination: url) {
                HStack {
                    Label("Open on GitHub", systemImage: "arrow.up.right.square")
                }
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Open pull request #\(url.lastPathComponent) on GitHub")
        } else if let address = session.pullRequest, !address.isEmpty {
            LabeledContent(pullRequestLabel, value: address).textSelection(.enabled)
        }
    }

    private var pullRequestLabel: String {
        if session.mergedSha != nil { return "Merged pull request" }
        return session.pullRequestReady == true ? "Pull request" : "Draft pull request"
    }
}
