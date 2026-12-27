import GaiaSDK
import SwiftUI

struct CodeDelegationPicker: View {
    @Binding var selection: CodeDelegation?
    let modes: [CodeDelegation]

    var body: some View {
        Picker("Delegation", selection: $selection) {
            Text("Off").tag(CodeDelegation?.none)
            ForEach(modes, id: \.self) { mode in
                Text(mode == .team ? "Agent team" : "Subagents").tag(Optional(mode))
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("code.delegation")

        if let selection {
            Text(selection == .team
                 ? "Specialists work together on this task. The lead agent handles all repository actions."
                 : "Specialists analyze separate assignments for this task. The lead agent handles all repository actions.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
