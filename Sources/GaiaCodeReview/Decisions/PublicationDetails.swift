import GaiaSDK
import SwiftUI

/// The destination and commit are from the exact review that the user opened.
struct PublicationDetails: View {
    let action: CodeAction
    let session: CodeSession

    var body: some View {
        if let destination = session.destination {
            LabeledContent("Destination", value: destination).textSelection(.enabled)
        }
        if action == .draft || action == .merge, let base = session.baseBranch {
            LabeledContent("Base branch", value: base).textSelection(.enabled)
        }
        if let sha = session.commitSha {
            // Keep Git identifiers exact. Automatic text wrapping can insert
            // a hyphen inside a SHA on compact screens.
            VStack(alignment: .leading, spacing: 5) {
                Text("Commit")
                ScrollView(.horizontal) {
                    Text(verbatim: sha).font(.footnote.monospaced()).fixedSize().textSelection(.enabled)
                }
                .foregroundStyle(.secondary)
            }
        }
        if let pullRequest = session.pullRequest {
            LabeledContent("Pull request", value: pullRequest).textSelection(.enabled)
        }
        if let effect {
            Label(effect, systemImage: action.symbol)
                .font(.callout)
                .foregroundStyle(action == .merge ? Color.red : Color.secondary)
        }
    }

    private var effect: String? {
        switch action {
        case .push: "Publish the reviewed commit to this destination once."
        case .draft: "Create a draft pull request on GitHub. The base branch stays unchanged."
        case .ready: "Take this pull request out of draft. GitHub may notify reviewers."
        case .merge: "Merge this pull request into the destination branch. This changes the shared repository."
        default: nil
        }
    }
}
