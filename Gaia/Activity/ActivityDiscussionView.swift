import GaiaSDK
import SwiftUI

struct ActivityDiscussionView: View {
    let api: ActivityClient
    let assignment: Delegation
    let destination: String
    let onSend: (CreateRunResponse) -> Void
    @EnvironmentObject private var settings: SettingsManager
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var review: ActivityDiscussion?
    @State private var question = "What has been verified so far, and what still needs my attention?"
    @State private var consent = false
    @State private var issue: String?
    @State private var sending = false
    @State private var refresh = UUID()
    @State private var unconfirmed = false
    @FocusState private var editing: Bool
    @ScaledMetric(relativeTo: .body) private var questionHeight: CGFloat = 112

    var body: some View {
        NavigationStack {
            Form {
                if phase == .active {
                    if let issue {
                        Section {
                            Label(issue, systemImage: "exclamationmark.triangle")
                            if !unconfirmed {
                                Button("Try again", systemImage: "arrow.clockwise") { refresh = UUID() }
                            }
                        }
                        if unconfirmed {
                            Section("Question") {
                                Text(verbatim: question).textSelection(.enabled)
                            }
                        }
                    } else if let review {
                        Section("Using this assignment · one turn") {
                            Text(verbatim: assignment.objective).font(.headline)
                            Text(verbatim: review.reference).font(.footnote).foregroundStyle(.secondary)
                            GaiaDetailLabel(title: "Destination", value: destination)
                            GaiaDetailLabel(title: "Model", value: review.model)
                            Button("Remove reference and cancel", role: .cancel) { dismiss() }
                        }
                        Section("Question") {
                            TextEditor(text: $question)
                                .scrollContentBackground(.hidden)
                                .frame(minHeight: min(questionHeight, 220))
                                .focused($editing)
                                .accessibilityLabel("Question for GAIA")
                        }
                        Section {
                            Toggle("Start a new regular chat", isOn: $consent)
                        } footer: {
                            Text("Send shares this question and reference with the model. GAIA can read the assignment in this chat, which may use memory even if you normally start Fresh. No actions are approved.")
                        }
                    } else {
                        ProgressView("Checking assignment…")
                    }
                }
            }
            .privacySensitive()
            .gaiaReadableListContent()
            .scrollDismissesKeyboard(.interactively)
            .disabled(sending)
            .interactiveDismissDisabled(sending)
            .navigationTitle("Discuss with GAIA")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { editing = false }
                }
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(sending) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sending ? "Sending…" : "Send") { Task { await submit() } }
                        .disabled(!consent || review == nil || issue != nil || sending ||
                                  question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .task(id: phase == .active ? refresh : nil) {
                consent = false
                review = nil
                guard phase == .active, !sending, !unconfirmed else { return }
                issue = nil
                do {
                    let value = try await api.prepareDiscussion(assignment, preferredModel: settings.selectedModel)
                    if !Task.isCancelled { review = value }
                } catch {
                    if !Task.isCancelled { issue = "The assignment or your access changed. Refresh before discussing it." }
                }
            }
        }
    }

    private func submit() async {
        guard consent, let review, !sending, !unconfirmed, phase == .active else { return }
        editing = false
        sending = true
        defer { sending = false }
        do {
            let run = try await api.discuss(review, question: question, regularChatConfirmed: consent,
                                            streaming: settings.providerStreamingEnabled)
            if phase == .active { onSend(run) }
        } catch {
            // A chat may have been created. Keep the draft readable but never offer to replay this write.
            unconfirmed = true
            consent = false
            issue = "Couldn’t confirm the discussion. Check Chats and refresh Activity before trying again."
        }
    }
}
