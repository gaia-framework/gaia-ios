import GaiaSDK
import SwiftUI

extension CodeAction {
    var title: String {
        switch self {
        case .comment: "Add comment"
        case .rerun: "Rerun checks"
        case .commit: "Review commit"
        case .push: "Review push"
        case .draft: "Review draft pull request"
        case .snapshot: "Inspect retained changes"
        case .recover: "Verify retained checkout"
        }
    }

    var symbol: String {
        switch self {
        case .comment: "text.bubble"
        case .rerun: "arrow.clockwise"
        case .commit: "checkmark.seal"
        case .push: "arrow.up.circle"
        case .draft: "arrow.triangle.pull"
        case .snapshot: "doc.text.magnifyingglass"
        case .recover: "checkmark.shield"
        }
    }
}

/// Each decision binds to exactly the revision and version shown on this sheet.
struct DecisionSheet: View {
    let api: CodeSessionsClient
    let item: CodeSession
    let catalog: CodeCapabilities
    let action: CodeAction
    let isCurrent: () -> Bool
    let anchor: CommentAnchor?
    let done: (CodeSession?) -> Void
    @State private var text = ""
    @State private var file = ""
    @State private var line = ""
    @State private var busy = false
    @State private var failure: String?
    @State private var requestID = UUID()

    private var actionTitle: String {
        action == .rerun && item.review?.checkStatus == .noResults ? "Run checks" : action.title
    }

    // Keep the full approval text on the action. A short navigation title
    // leaves room for Cancel and larger text on compact devices.
    private var navigationTitle: String {
        switch action {
        case .draft: "Draft pull request"
        case .snapshot: "Retained changes"
        case .recover: "Verify checkout"
        default: actionTitle
        }
    }

    private var needsText: Bool { action == .commit || action == .comment || action == .draft }

    private var confirmTitle: String {
        switch action {
        case .draft: "Create draft on GitHub"
        case .commit: "Approve commit only"
        case .push: "Approve push"
        default: actionTitle
        }
    }
    private var canSubmit: Bool {
        !busy && failure == nil && action.accepts(body: needsText ? text : nil)
            && api.allowsReview(action, on: item, capabilities: catalog)
            && (line.isEmpty || (Int(line) ?? 0) > 0)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Repository", value: item.repository)
                    LabeledContent("Host", value: item.host)
                    LabeledContent("Branch", value: item.branch)
                    LabeledContent(
                        action == .snapshot ? "Starting commit" : "Revision",
                        value: action.revision(for: item) ?? ""
                    ).textSelection(.enabled)
                    if action == .snapshot {
                        Text("Inspect the retained checkout. No interrupted commands or prompts will run again.")
                    }
                    if action == .recover {
                        Text(
                            "Verify these saved changes against the checkout. Run checks separately before committing.")
                    }
                    if action == .rerun {
                        Label("Run the configured checks once on this checkout.", systemImage: "checklist")
                        if let checks = item.review?.checks, !checks.isEmpty {
                            DisclosureGroup("Previous checks") {
                                ForEach(checks.indices, id: \.self) { index in
                                    Text(verbatim: checks[index].name)
                                        .font(.callout.monospaced()).textSelection(.enabled)
                                }
                            }
                        }
                    }
                    if let destination = item.destination, action == .push || action == .draft {
                        LabeledContent("Destination", value: destination).textSelection(.enabled)
                        Label(
                            action == .draft
                                ? "Create one draft pull request on GitHub. This will not merge the branch."
                                : "Publish the reviewed commit to this destination once.",
                            systemImage: "arrow.up.circle"
                        )
                        .font(.callout).foregroundStyle(.secondary)
                    }
                    if action == .commit {
                        Label("Approves this commit only. Pushing requires a separate decision.", systemImage: "lock")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if action == .push || action == .draft, let sha = item.commitSha {
                        LabeledContent("Commit", value: sha).textSelection(.enabled)
                    }
                } header: {
                    Text("Review")
                } footer: {
                    Text("Cancel to leave this session unchanged.")
                }
                if action == .comment, let files = item.review?.files, !files.isEmpty {
                    Section("Location") {
                        Picker("File", selection: $file) {
                            Text("Entire review").tag("")
                            ForEach(files.indices, id: \.self) { index in
                                Text(files[index].path).tag(files[index].path)
                            }
                        }.onChange(of: file) { old, new in
                            if !old.isEmpty || new != anchor?.path { line = "" }
                        }
                        if !file.isEmpty { TextField("Line number (optional)", text: $line) }
                    }
                }
                if needsText {
                    if action == .draft {
                        TextField("Pull request title", text: $text)
                    } else {
                        TextField(action == .comment ? "Comment" : "Commit message", text: $text, axis: .vertical)
                            .lineLimit(3...8)
                    }
                    if !text.isEmpty && !action.accepts(body: text) {
                        let limit = action == .draft ? 200 : action == .commit ? 500 : 4000
                        Text(
                            action == .draft
                                ? "Use a single-line title up to 200 characters."
                                : "Enter text up to \(limit) characters."
                        )
                        .font(.callout).foregroundStyle(.secondary)
                    }
                }
                if action == .commit || action == .push || action == .draft || action == .recover,
                    let review = item.review
                {
                    Section(action == .commit ? "Changes to commit" : "Reviewed changes") {
                        if review.truncated {
                            Label("Only part of the patch is available.", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.secondary)
                        }
                        if review.diff.isEmpty {
                            Text(
                                action == .recover
                                    ? "No saved patch text."
                                    : "No patch text is available. Verify the commit and destination before approving.")
                        } else {
                            ScrollView([.horizontal, .vertical]) {
                                Text(verbatim: review.diff).font(.system(.caption, design: .monospaced)).textSelection(
                                    .enabled)
                            }.frame(minHeight: 110, idealHeight: 200, maxHeight: 320, alignment: .topLeading)
                        }
                    }
                }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                } else if busy {
                    ProgressView("Waiting for confirmation…")
                } else {
                    Button(confirmTitle) {
                        Task { await submit() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmit)
                }
            }
            .disabled(busy)
            .formStyle(.grouped)
            .navigationTitle(navigationTitle)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .onAppear {
                if let anchor {
                    file = anchor.path
                    line = String(anchor.line)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(failure == nil ? "Cancel" : "Refresh") { done(nil) }.disabled(busy)
                }
            }
            .interactiveDismissDisabled(busy || !text.isEmpty)
            .scrollDismissesKeyboard(.interactively)
            #if os(macOS)
                .frame(minWidth: 520, minHeight: 500)
            #endif
        }
    }

    private func submit() async {
        guard canSubmit, isCurrent() else { return }
        busy = true
        defer { busy = false }
        do {
            if catalog.verifiesWorktree(item), action != .rerun {
                guard try await api.freshness(of: item) == .current, isCurrent() else {
                    failure = "Files changed. Refresh and review the worktree before approving."
                    return
                }
            }
            let result = try await api.act(
                action, on: item, capabilities: catalog,
                body: needsText ? text : nil, path: file.isEmpty ? nil : file,
                line: Int(line), requestId: requestID)
            if isCurrent() { done(result) }
        } catch NetworkError.httpError(409, _), NetworkError.apiError(409, _, _) {
            failure = "The session changed. Refresh before deciding again."
        } catch {
            failure =
                codeDenied(error)
                ? "Access is no longer available."
                : "No confirmation received. Refresh and verify the result before trying again."
        }
    }
}
