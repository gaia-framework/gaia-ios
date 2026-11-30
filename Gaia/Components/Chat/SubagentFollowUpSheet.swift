import SwiftUI

/// A focused editor keeps follow-up reachable without putting a form after a long transcript.
struct SubagentFollowUpSheet: View {
    @ObservedObject var model: SubagentWorkerModel
    var didSend: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(model.worker.displayName).font(.headline)
                    TextField("Follow-up instruction", text: $model.draft, axis: .vertical)
                        .lineLimit(3...10)
                        .disabled(model.pendingOperation != nil || model.busy)
                        .accessibilityIdentifier("subagents.followup.text")
                } footer: {
                    if let notice = model.retentionNotice { Text(notice) }
                }
                Section {
                    Button(model.pendingOperation != nil ? "Recover original instruction" : "Send follow-up") {
                        Task {
                            await model.followUp()
                            if model.pendingOperation == nil && model.draft.isEmpty {
                                didSend()
                                dismiss()
                            }
                        }
                    }
                    .disabled(model.pendingOperation != nil
                        ? !model.canRecoverFollowUp
                        : !model.canFollowUp || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if model.busy {
                        ProgressView(model.pendingOperation == nil ? "Sending…" : "Recovering instruction…")
                    }
                    if model.pendingOperation != nil {
                        Text("Retries send the original instruction without creating a duplicate.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if model.needsRecovery {
                        Text("Refresh the worker’s state before sending another instruction.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("Refresh current state") { Task { await model.refresh() } }
                            .disabled(model.busy)
                    }
                    if let error = model.error { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Follow up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(.primary)
    }
}
