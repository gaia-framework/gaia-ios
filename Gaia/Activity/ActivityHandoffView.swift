import GaiaSDK
import SwiftUI

/// A handoff is an explicit, short-lived reference. Never place it on the pasteboard,
/// save it in scene storage or replay a claim on a reconnect.
struct ActivityHandoffView: View {
    let api: ActivityClient
    let assignment: Delegation?
    let onOpen: (String) -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var authority = OAuthCredentialState.shared.currentAuthority
    @State private var entry = ""
    @State private var ticket: ActivityHandoff?
    @State private var expiry: Date?
    @State private var issue: String?
    @State private var busy = false
    @State private var visible = false

    private var current: Bool {
        authority == OAuthCredentialState.shared.currentAuthority && phase == .active && visible
    }
    private var code: String { entry.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var progressLabel: String {
        if assignment == nil { return "Opening assignment…" }
        return ticket == nil ? "Creating code…" : "Revoking code…"
    }

    var body: some View {
        Form {
            if current {
                if let issue { Label(issue, systemImage: "info.circle") }
                if let assignment {
                    Section("Share this assignment") {
                        Text(verbatim: assignment.objective).font(.headline)
                        Text("On your other device, open Activity and choose Continue from another device. Only this account can open the assignment.")
                    }
                    Section {
                        if let ticket, let expiry {
                            Text(verbatim: ticket.code)
                                .font(.title.monospaced().bold())
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                                .accessibilityLabel(ticket.code.map(String.init).joined(separator: " "))
                                .accessibilityIdentifier("activity.handoff.code")
                            LabeledContent("Expires in") {
                                Text(timerInterval: min(Date(), expiry)...expiry, countsDown: true)
                                    .monospacedDigit()
                                    .multilineTextAlignment(.trailing)
                            }
                            Button("Revoke code", role: .destructive) { Task { await revoke(ticket) } }
                                .accessibilityIdentifier("activity.revoke")
                        } else {
                            Button("Create one-time code") { Task { await generate(assignment) } }
                                .accessibilityIdentifier("activity.generate")
                        }
                    } footer: {
                        Text("Keep this screen open. Codes expire after 60 seconds or one use. Sharing never approves work.")
                    }
                } else {
                    Section {
                        TextField("One-time code", text: $entry)
                            .font(.body.monospaced())
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .accessibilityIdentifier("activity.code")
                        Button("Open assignment") { Task { await claim() } }
                            .disabled(!(6...80).contains(code.utf8.count))
                            .accessibilityIdentifier("activity.continue")
                    } footer: {
                        Text("Use the code on your other device. Opening the assignment does not start or approve any work.")
                    }
                }
                if busy { ProgressView(progressLabel) }
            }
        }
        .privacySensitive()
        .scrollDismissesKeyboard(.interactively)
        .gaiaReadableListContent()
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .navigationTitle("Continue activity")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") { dismiss() }.disabled(busy)
            }
        }
        .onAppear { visible = true }
        .onDisappear { visible = false; clear() }
        .onChange(of: phase) { if phase != .active { clear() } }
        .task(id: expiry) {
            guard let expiry else { return }
            do { try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow))) } catch { return }
            guard self.expiry == expiry else { return }
            self.expiry = nil
            ticket = nil
            issue = "Code expired."
        }
    }

    private func clear() {
        entry = ""
        expiry = nil
        if let ticket {
            self.ticket = nil
            Task { _ = try? await api.revoke(code: ticket.code) }
        }
    }

    private func generate(_ assignment: Delegation) async {
        guard !busy, current, ticket == nil else { return }
        busy = true
        issue = nil
        defer { busy = false }
        do {
            let started = Date()
            let value = try await api.handoff(assignment)
            guard current else { _ = try? await api.revoke(code: value.code); return }
            expiry = started.addingTimeInterval(60)
            ticket = value
        } catch {
            issue = ActivityProblem.message(error, writing: true)
        }
    }

    private func revoke(_ value: ActivityHandoff) async {
        guard !busy, current, value.code == ticket?.code else { return }
        busy = true
        defer { busy = false }
        do {
            let revoked = try await api.revoke(code: value.code)
            ticket = nil
            expiry = nil
            issue = revoked ? "Code revoked." : "This code is no longer active."
        } catch {
            issue = "Couldn’t confirm revocation. The code may still be active until it expires."
        }
    }

    private func claim() async {
        guard !busy, current else { return }
        busy = true
        issue = nil
        defer { busy = false; entry = "" }
        do {
            let value = try await api.claim(code: code)
            if current { onOpen(value.id) }
        } catch {
            issue = "Couldn’t open this assignment. Check the account and server, then request a new code."
        }
    }
}
