import GaiaSDK
import SwiftUI

/// A tool decision never shares the question draft or the debugging consent toggle.
struct CodeToolApproval: View {
    @Environment(\.codeDecisionCallBar) private var callBar
    let api: CodeSessionsClient
    let session: CodeSession
    let approval: CodeSession.ToolApproval
    let catalog: CodeCapabilities
    let isCurrent: () -> Bool
    let refresh: (CodeSession?) -> Void

    @State private var presented = false
    @State private var busy = false
    @State private var unknown = false
    @State private var denied = false

    var body: some View {
        Button { presented = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "shield.lefthalf.filled").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text(unknown ? "Check approval status" : "Approval requested")
                        .font(.caption.weight(.semibold))
                    Text(verbatim: approval.summary).lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("code.approval")
        .sheet(isPresented: $presented) {
            NavigationStack {
                Form {
                    Section {
                        Text(verbatim: approval.summary).font(.headline)
                        LabeledContent("Repository", value: session.repository)
                        LabeledContent("Branch", value: session.branch)
                        LabeledContent("Host", value: session.host)
                        if let date = approval.requestedAt {
                            LabeledContent("Requested", value: date.formatted(date: .abbreviated, time: .shortened))
                        }
                    }
                    Section {
                        ForEach(approval.tools.indices, id: \.self) { index in
                            let tool = approval.tools[index]
                            VStack(alignment: .leading, spacing: 6) {
                                Text(verbatim: tool.name).font(.body.monospaced().weight(.semibold))
                                Text(verbatim: tool.summary)
                                if let detail = tool.detail, !detail.isEmpty {
                                    Text(verbatim: detail).font(.callout.monospaced())
                                        .padding(10)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                                }
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .padding(.vertical, 4)
                        }
                    } header: {
                        Text("Proposed actions (\(approval.tools.count))")
                    } footer: {
                        Text(approval.reviewable
                             ? "Approve once allows only the actions above. It doesn’t change this session’s permissions."
                             : "The proposal is incomplete. Approval is unavailable.")
                    }
                }
                .formStyle(.grouped)
                .safeAreaInset(edge: .top, spacing: 0) { callBar }
                .navigationTitle("Review actions")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { presented = false }.disabled(busy)
                    }
                }
                .safeAreaInset(edge: .bottom) { actions }
            }
            .interactiveDismissDisabled(busy)
            #if os(macOS)
            .frame(minWidth: 460, idealWidth: 520, minHeight: 480, idealHeight: 570)
            #endif
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 8) {
            if denied {
                Text("Access could not be confirmed. Sign in again and reopen this task before approving.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if unknown {
                Text("Decision unconfirmed. Refresh to check the pending request before deciding again.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                if unknown {
                    Button("Refresh status") { Task { await send(nil) } }
                        .accessibilityIdentifier("code.approval.refresh")
                } else {
                    Button("Reject", role: .destructive) { Task { await send(.reject) } }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("code.approval.reject")
                    Button("Approve once") { Task { await send(.approve) } }
                        .buttonStyle(.borderedProminent)
                        .disabled(!approval.reviewable)
                        .accessibilityIdentifier("code.approval.approve")
                }
            }
            .disabled(busy)
        }
        .padding()
        .background(.bar)
    }

    private func send(_ decision: CodeSession.ToolApproval.Decision?) async {
        guard !busy, isCurrent(), unknown == (decision == nil) else { return }
        busy = true
        defer { busy = false }
        do {
            if let decision {
                let result = try await api.decide(session, approval: approval, decision: decision, capabilities: catalog)
                guard isCurrent() else { return }
                unknown = result.approval?.id == approval.id
                presented = unknown
                refresh(result)
                return
            }
        } catch {
            guard isCurrent() else { return }
            unknown = true
            if codeDenied(error) {
                denied = true
                refresh(nil)
                return
            }
        }

        // The only automatic follow-up after an uncertain decision is a read.
        do {
            let current = try await api.detail(id: session.id)
            guard isCurrent() else { return }
            presented = current.approval == approval
            denied = false
            unknown = decision != nil && presented
            refresh(current)
        } catch {
            if isCurrent(), codeDenied(error) { refresh(nil) }
        }
    }
}
