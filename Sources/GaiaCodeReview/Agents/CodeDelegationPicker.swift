import GaiaSDK
import SwiftUI

struct CodeDelegationPicker: View {
    @Binding var selection: CodeDelegation?
    @Binding var workspace: CodeAgentWorkspace?
    let modes: [CodeDelegation]
    let workspaces: [CodeAgentWorkspace]
    let local: Bool

    var body: some View {
        Picker("Agents", selection: $selection) {
            Text("Off").tag(CodeDelegation?.none)
            ForEach(modes, id: \.self) { mode in
                Text(mode == .team ? "Agent team" : "Subagents").tag(Optional(mode))
            }
        }
        .pickerStyle(.menu)
        .accessibilityHint("Use independent specialists or a coordinated team for this task.")
        .accessibilityIdentifier("code.delegation")

        if selection != nil {
            if !workspaces.isEmpty {
                Picker("Workspace", selection: $workspace) {
                    ForEach(workspaces, id: \.self) { choice in
                        Text(choice == .shared ? "Shared workspace" : "Separate worktrees").tag(Optional(choice))
                    }
                    Text("Advice only").tag(CodeAgentWorkspace?.none)
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("code.delegation.workspace")
            }

            Text(description)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var description: String {
        switch workspace {
        case .shared:
            return "Agents edit the task files together, with revision and approval checks."
        case .isolated:
            return local
                ? "Temporary server worktrees use files the lead reads. The lead reviews changes before importing them."
                : "Agents edit separate copies. The lead reviews changes before importing them."
        case nil:
            return "Agents advise on this task. Only the lead can change files."
        }
    }
}
