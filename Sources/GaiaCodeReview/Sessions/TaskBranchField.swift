import GaiaSDK
import SwiftUI

struct TaskBranchField: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var name: String
    let base: String
    let editing: Bool

    var body: some View {
        if editing {
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("Task branch") {
                    TextField("Task branch", text: $name, prompt: Text("Automatic"))
                        .labelsHidden()
                        .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.asciiCapable)
                        #endif
                        .accessibilityIdentifier("code.task.branch")
                }
                if name.isEmpty {
                    Text("Leave blank to create a gaia/ branch from \(base).")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Button("Use automatic branch") { name = "" }
                        .buttonStyle(.borderless)
                }
            }
        } else if !name.isEmpty {
            LabeledContent("Task branch", value: name)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Task branch")
                .accessibilityValue(name)
                .accessibilityIdentifier("code.task.branch.summary")
        }
        if !name.isEmpty && !CodeTaskBranch.accepts(name, base: base) {
            Text(name.lowercased() == base.lowercased()
                 ? "Choose a new branch distinct from the base."
                 : "Use a new branch such as feature/calendar with up to 128 characters.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}
