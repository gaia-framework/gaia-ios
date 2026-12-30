import GaiaSDK
import SwiftUI

/// The caller owns the draft. A change here is submitted only with a direct task request.
public struct CodeDebugPermissions: View {
    private enum Scope: Hashable { case off, turn, session }

    @Binding private var allowed: Bool
    @Binding private var permissions: CodeSession.Permissions
    private let sessionSupported: Bool
    private let canDebug: Bool
    private let tools: [String]
    private let compact: Bool
    private let onPresent: () -> Void
    @State private var presented = false
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(
        allowed: Binding<Bool>, permissions: Binding<CodeSession.Permissions> = .constant(.init()),
        sessionSupported: Bool = false, canDebug: Bool = true, tools: [String] = [],
        compact: Bool = false, onPresent: @escaping () -> Void = { /* A standalone picker has no host focus to clear. */ }
    ) {
        _allowed = allowed
        _permissions = permissions
        self.sessionSupported = sessionSupported
        self.canDebug = canDebug
        self.tools = tools
        self.compact = compact
        self.onPresent = onPresent
    }

    private var debug: Binding<Scope> {
        Binding(get: {
            if permissions.debug { return .session }
            return allowed ? .turn : .off
        }, set: { choice in
            permissions.debug = choice == .session
            allowed = choice == .turn
        })
    }

    private var active: Bool { permissions.active || allowed }

    private var summary: String {
        var labels = [String]()
        if permissions.autoApprove { labels.append("Auto") }
        if permissions.debug { labels.append("Session debugging") }
        if allowed { labels.append("Debugging on for this turn") }
        if !labels.isEmpty { return labels.joined(separator: " · ") }
        return tools.isEmpty ? "Debugging off" : "Ask when required"
    }

    public var body: some View {
        Button {
            onPresent()
            presented = true
        } label: {
            HStack(spacing: 6) {
                if !compact {
                    TaskFormLabel(title: "Tool approvals", value: summary,
                                  icon: active ? "checkmark.shield.fill" : "shield", indicator: "chevron.forward")
                } else {
                    Image(systemName: active ? "checkmark.shield.fill" : "shield")
                    #if os(macOS)
                    ViewThatFits(in: .horizontal) {
                        Text(verbatim: active ? summary : "Permissions").fixedSize()
                        if active { Text("On") }
                        else { Color.clear.frame(width: 0, height: 0) }
                    }
                    #else
                    if permissions.autoApprove {
                        Text("Auto").font(.caption.weight(.semibold)).lineLimit(1).fixedSize()
                    }
                    #endif
                }
            }
            .foregroundStyle(active ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .frame(minWidth: compact ? activityHitHeight : 0, minHeight: activityHitHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("code.permissions")
        .accessibilityLabel(compact ? "Permissions" : "Tool approvals")
        .accessibilityValue(summary)
        .help(compact ? "Permissions · \(summary)" : "Tool approvals · \(summary)")
        .popover(isPresented: $presented) {
            CodeSettingsPopover(title: compact ? "Permissions" : "Tool approvals",
                                identifier: "code.permissions.done", presented: $presented) {
                Form {
                    if canDebug {
                        Section {
                            if sessionSupported {
                                Picker("Debugging", selection: debug) {
                                    Text("Off").tag(Scope.off)
                                    Text("This turn").tag(Scope.turn)
                                    Text("Session").tag(Scope.session)
                                }
                                .approvalPickerStyle(size: typeSize)
                                .accessibilityIdentifier("code.debugScope")
                            } else {
                                Toggle("Allow debugging this turn", isOn: $allowed)
                                    .toggleStyle(.switch)
                                    .accessibilityIdentifier("code.allowDebug")
                            }
                        } header: {
                            Text("Debugging")
                        } footer: {
                            Text("The agent can run an isolated copy and share variables, output and page text with the selected model.")
                        }
                    }
                    if sessionSupported && !tools.isEmpty {
                        Section {
                            Picker("Tool approvals", selection: $permissions.autoApprove) {
                                Text("Ask when required").tag(false)
                                Text("Auto").tag(true)
                            }
                            .approvalPickerStyle(size: typeSize)
                            .accessibilityIdentifier("code.approvalMode")
                            ForEach(tools, id: \.self) { tool in
                                Text(verbatim: tool).font(.callout.monospaced()).textSelection(.enabled)
                            }
                        } header: {
                            Text("Tool approvals")
                        } footer: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Auto permits only the listed tools. Pending requests still need a decision.")
                                if tools.contains("code_workspace") {
                                    Text("Workspace access includes file edits and checks in this task’s checkout.")
                                        .fontWeight(.medium)
                                }
                            }
                        }
                    }
                    Section {
                        Text(sessionSupported
                             ? "Session permissions start with your next submission and include queued follow-ups. You can revoke them in Activity. Publishing stays separate."
                             : "This permission ends after one turn. It does not approve commits or publishing.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .formStyle(.grouped)
            }
            #if os(macOS)
            .frame(width: 410, height: tools.isEmpty ? 305 : 565)
            #else
            .frame(idealWidth: 392, idealHeight: tools.isEmpty ? 380 : 696)
            .presentationDetents([.fraction(tools.isEmpty ? 0.56 : 0.87), .large])
            #endif
        }
    }
}

private extension View {
    @ViewBuilder
    func approvalPickerStyle(size: DynamicTypeSize) -> some View {
        if size >= .xxLarge {
            pickerStyle(.inline)
        } else {
            pickerStyle(.segmented)
        }
    }
}
