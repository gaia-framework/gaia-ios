import SwiftUI

/// Debugging shares more than a normal check. Consent belongs only to the next direct turn.
struct CodeDebugPermissions: View {
    @Binding var allowed: Bool
    var compact = false
    var onPresent: () -> Void = {}
    @State private var presented = false

    private var showCaption: Bool {
        #if os(macOS)
        true
        #else
        allowed
        #endif
    }

    var body: some View {
        Button {
            onPresent()
            presented = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: allowed ? "checkmark.shield.fill" : "shield")
                if !compact {
                    Text("Permissions")
                    Spacer(minLength: 8)
                    Text(allowed ? "Debugging on" : "Debugging off").foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                } else if showCaption {
                    Text(allowed ? "Debug on" : "Permissions").lineLimit(1)
                }
            }
            .foregroundStyle(allowed ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .frame(minWidth: compact ? 36 : 0, minHeight: compact ? 36 : 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("code.permissions")
        .accessibilityLabel("Permissions")
        .accessibilityValue(allowed ? "Debugging on for this turn" : "Debugging off")
        .help("Permissions for this turn")
        .popover(isPresented: $presented) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Toggle("Allow debugging this turn", isOn: $allowed)
                            .toggleStyle(.switch)
                            .font(.headline)
                            .accessibilityIdentifier("code.allowDebug")
                        Text("The agent can run an isolated copy and share variables, output and page text with the selected model.")
                        Divider()
                        Text("This permission ends after one turn. It does not approve commits or publishing.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .padding()
                }
                .navigationTitle("Permissions")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { presented = false }
                            .accessibilityIdentifier("code.permissions.done")
                    }
                }
            }
            #if os(macOS)
            .frame(width: 370, height: 258)
            #else
            .frame(idealWidth: 370, idealHeight: 320)
            .presentationDetents([.medium, .large])
            #endif
        }
    }
}
