import GaiaSDK
import SwiftUI

struct TaskWorkspaceSelection: Equatable {
    var mode: CodeTaskAccess = .workspace
    var base: String?
    var branchChoices: CodeBranches?
    var additional: [String]?

    init(target: CodeCapabilities.Target? = nil) {
        // An account with only read access must never request workspace or full access by default.
        if let target, !target.permittedAccess.contains(.workspace) { mode = .read }
    }
}

private extension CodeTaskAccess {
    var title: String {
        switch self {
        case .read: "Read only"
        case .workspace: "Workspace access"
        case .full: "Full access"
        }
    }

    var icon: String {
        switch self {
        case .read: "eye"
        case .workspace: "folder"
        case .full: "exclamationmark.shield"
        }
    }
}

/// Local hosts also offer checkout details when the server has no branch controls.
struct TaskWorkspaceHost: View {
    let target: CodeCapabilities.Target
    var changed = false
    @Binding var expanded: Bool
    let onPresent: () -> Void

    var body: some View {
        LabeledContent("Host") {
            HStack(spacing: 8) {
                Text(verbatim: target.host)
                Button {
                    onPresent()
                    expanded.toggle()
                } label: {
                    Image(systemName: expanded || changed ? "ellipsis.circle.fill" : "ellipsis.circle")
                        .font(.title3)
                        #if os(iOS)
                        .frame(minWidth: 44, minHeight: 44)
                        #endif
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("More settings")
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .accessibilityHint(target.local == true
                    ? "Review the starting commit, refresh the checkout and change workspace settings."
                    : "Task branch, additional repositories and GitHub settings.")
                .accessibilityIdentifier("code.task.options")
                .help("Workspace settings")
            }
        }
    }
}

/// Selection is scoped to a single task and its advertised host. It never changes a grant.
struct TaskWorkspaceSettings: View {
    let api: CodeSessionsClient
    let target: CodeCapabilities.Target
    let catalog: CodeCapabilities
    let githubURL: URL?
    let paired: Bool
    var singleRepository = false
    @Binding var name: String
    @Binding var choices: TaskWorkspaceSelection
    @Binding var expanded: Bool
    let onPresent: () -> Void
    @State private var confirmingFull = false
    @State private var selectingRepositories = false

    private var alternatives: [CodeCapabilities.Target] { catalog.relatedTargets(for: target) }
    private var changed: Bool {
        !name.isEmpty || choices.base != nil || choices.additional != nil || choices.mode != .workspace
    }

    var body: some View {
        TaskWorkspaceHost(target: target, changed: changed, expanded: $expanded, onPresent: onPresent)
        StartingBranchPicker(api: api, target: target, choices: $choices, onPresent: onPresent)
        if catalog.customBranches == true {
            TaskBranchField(name: $name, base: choices.base ?? target.branch, editing: expanded)
        } else if !name.isEmpty {
            Button("Clear unavailable task branch") { name = "" }
        }
        if expanded, !singleRepository, !alternatives.isEmpty {
            additionalRepositories
        } else if let ids = choices.additional {
            LabeledContent("Additional repositories", value: ids.isEmpty ? "None" : "\(ids.count) selected")
        }
        if target.accessModes != nil {
            permissions
        }
        if expanded, let repository = target.githubRepository {
            LabeledContent("GitHub") {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(verbatim: repository)
                    Text(githubSource).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        if expanded, let githubURL {
            CodeGitHubConnection(url: githubURL)
            .accessibilityHint("Opens GitHub settings in GAIA Assistant.")
            .accessibilityIdentifier("code.task.github")
        }
    }

    private var githubSource: String {
        guard target.githubAccount == true else { return "Server connection" }
        switch target.githubAccess {
        case "maintain": return "GAIA account · Maintain"
        case "contribute": return "GAIA account · Contribute"
        default: return "GAIA account · Read only"
        }
    }

    private var additionalRepositories: some View {
        let summary = choices.additional.map { "\($0.count) of \(alternatives.count)" } ?? "All eligible"
        return Button {
            onPresent()
            selectingRepositories = true
        } label: {
            TaskFormLabel(title: "Additional repositories", value: summary, indicator: "chevron.forward")
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("code.task.additional")
        .sheet(isPresented: $selectingRepositories) {
            AdditionalRepositories(targets: alternatives, primary: target.name, selected: choices.additional) {
                choices.additional = $0
            }
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 6) {
            TaskFormMenu(title: "Permissions", value: choices.mode.title, identifier: "code.task.access",
                         icon: choices.mode.icon, warning: choices.mode == .full) {
                ForEach(target.permittedAccess.filter { $0 != .full || paired }, id: \.rawValue) { mode in
                    Button {
                        onPresent()
                        if mode == .full { confirmingFull = true } else { choices.mode = mode }
                    } label: {
                        Label(mode.title, systemImage: choices.mode == mode ? "checkmark" : mode.icon)
                    }
                }
            }
            .alert("Allow full access for this task?", isPresented: $confirmingFull) {
                Button("Cancel", role: .cancel) { confirmingFull = false }
                Button("Allow full access", role: .destructive) { choices.mode = .full }
            } message: {
                Text(fullWarning)
            }
            if !target.permittedAccess.contains(choices.mode) {
                Text("Choose a permission level available on this host.").foregroundStyle(.secondary)
            } else if choices.mode == .full {
                Text(fullWarning).font(.callout).foregroundStyle(.secondary)
            } else if choices.mode == .read || expanded {
                Text(choices.mode == .read ? "Inspect code without changing files." : "Edit files in the task workspace.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }

    private var fullWarning: String {
        target.local == true
            ? "Commands on \(target.host) can access the signed-in user’s files and credentials, including GitHub credentials outside GAIA. Only proceed if you trust this task."
            : "Commands may access files and credentials in the managed environment. Only proceed if you trust this task."
    }
}
