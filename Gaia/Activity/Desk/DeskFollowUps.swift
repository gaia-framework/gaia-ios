import GaiaSDK
import SwiftUI

/// Personal, owner-created checks only. No mailbox request runs until an account and Sent search are chosen.
struct DeskFollowUps: View {
    @ObservedObject var model: DeskModel
    @Environment(\.scenePhase) private var phase
    @State private var settings: InsightPreferences?
    @State private var tracking: [MailFollowUp]?
    @State private var selection = ""
    @State private var message: DeskEntry?
    @State private var deadline = Date().addingTimeInterval(86_400)
    @State private var request = UUID()
    @State private var stop: MailFollowUp?
    @State private var confirming = false
    @State private var busy = false
    @State private var problem: String?

    private var allowed: [DeskAccount] { model.accounts.filter { $0.canRead(.mail) } }
    private var account: DeskAccount? { allowed.first { $0.id == selection } }

    private var enabled: Bool { settings?.allowsDeskMailChecks == true }

    private var timeZone: TimeZone {
        settings.flatMap { InsightTimeZone.resolve($0.timeZone) } ?? TimeZone.current
    }

    private var range: ClosedRange<Date> {
        let now = Date()
        return now...now.addingTimeInterval(90 * 86_400)
    }

    var body: some View {
        Form {
            if let problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle")
                    Button("Refresh") { Task { await load() } }
                }
            }
            if let tracking {
                setup
                Section("Your follow-ups") {
                    if tracking.isEmpty {
                        Text("No sent messages being tracked.").foregroundStyle(.secondary)
                    }
                    ForEach(tracking) { item in row(item) }
                }
            } else if problem == nil {
                ProgressView("Checking availability…")
            }
        }
        .disabled(busy)
        .navigationTitle("Mail follow-ups")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .opacity(phase == .active && model.current ? 1 : 0)
        .refreshable { await load() }
        .task(id: phase) {
            confirming = false
            stop = nil
            if phase == .active { await load() }
        }
        .confirmationDialog("Check this thread for a reply?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Start follow-up") { Task { await start() } }
            Button("Go back", role: .cancel) {}
        } message: {
            Text(verbatim: [account?.name, message?.title, message?.followUpEmail,
                            display(deadline, in: timeZone)].compactMap { $0 }.joined(separator: "\n"))
        }
        .confirmationDialog("Remove this follow-up?", isPresented: Binding(
            get: { stop != nil }, set: { if !$0 { stop = nil } }
        ), titleVisibility: .visible, presenting: stop) { item in
            Button("Remove follow-up", role: .destructive) { Task { await cancel(item) } }
                .accessibilityIdentifier("desk.stopfollowup")
            Button("Keep", role: .cancel) {}
        } message: { item in
            Text(verbatim: item.expectedEmail + "\nNo message will be changed.")
        }
    }

    private var setup: some View {
        Section {
            if settings?.shadow == true {
                Text("Turn off preview mode in Insights to start checking for replies.")
            } else if !enabled {
                Text("Enable Personal Insights, Follow-ups and the mailbox source in Insights settings to track a reply.")
            } else if allowed.isEmpty {
                Text("Connect a mailbox and allow mail reading in Integrations.")
            } else {
                Picker("Mailbox", selection: $selection) {
                    Text("Choose account").tag("")
                    ForEach(allowed) { account in Text(verbatim: account.name).tag(account.id) }
                }
                .accessibilityIdentifier("desk.mailbox")
                .onChange(of: selection) { message = nil }
                if let account {
                    NavigationLink(message == nil ? "Choose a sent message" : "Change message") {
                        DeskLookup(model: model, source: .mail, account: account, sentOnly: true) { owner, entry in
                            guard owner == self.account, entry.canTrackReply else { return }
                            message = entry
                        }
                    }
                    if let message, let recipient = message.followUpEmail {
                        Text(verbatim: message.title)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Reply from").font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: recipient).fixedSize(horizontal: false, vertical: true)
                        }
                        DatePicker("Check by", selection: $deadline, in: range)
                            .environment(\.timeZone, timeZone)
                        Text(verbatim: timeZone.identifier).font(.footnote).foregroundStyle(.secondary)
                        Button("Review follow-up") { confirming = true }.disabled(!range.contains(deadline))
                    }
                }
            }
        } header: {
            Text("Check for a reply")
        } footer: {
            Text("Choose one sent message and a deadline within 90 days. Personal Insights can check for the recipient’s reply. Nothing is sent.")
        }
    }

    private func row(_ item: MailFollowUp) -> some View {
        let owner = allowed.first { $0.provider == item.provider && $0.accountId == item.providerAccountId }
        return VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: item.expectedEmail).font(.headline)
            Text(verbatim: owner?.name ?? item.provider.name).foregroundStyle(.secondary)
            Text(status(item.status))
            if let date = parse(item.dueAt), let zone = InsightTimeZone.resolve(item.timeZone) {
                Text(verbatim: display(date, in: zone)).font(.footnote)
            } else {
                Text(verbatim: item.dueAt).font(.footnote)
            }
            if let checked = item.checkedAt, let date = parse(checked) {
                Text("Last checked \(date.formatted())").font(.footnote).foregroundStyle(.secondary)
            }
            Button("Remove follow-up", role: .destructive) { stop = item }.buttonStyle(.borderless)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func status(_ value: String) -> String {
        switch value {
        case "waiting": "Waiting for a reply"
        case "due": "Due for follow-up"
        case "reply": "Reply detected"
        case "check": "Review the thread in your mail app"
        case "unavailable": "Unable to check this thread"
        case "expired": "Follow-up expired"
        default: "Check status in Insights"
        }
    }

    private func parse(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    private func display(_ date: Date, in zone: TimeZone) -> String {
        var format = Date.FormatStyle(date: .abbreviated, time: .shortened)
        format.timeZone = zone
        return date.formatted(format) + " · " + zone.identifier
    }

    private func load() async {
        guard model.current, !busy else { return }
        let token = UUID()
        request = token
        do {
            let results = try await model.api.mailFollowUps()
            let preferences = try? await model.insights.preferences()
            guard request == token, model.current, !Task.isCancelled else { return }
            tracking = results
            settings = preferences
            problem = nil
        } catch {
            guard request == token, model.current, !Task.isCancelled else { return }
            problem = "Mail follow-ups are unavailable. Check your connection and whether the server supports this feature."
            tracking = nil
            settings = nil
        }
    }

    private func start() async {
        guard !busy, enabled, phase == .active, model.current, let account, let message,
              message.canTrackReply, range.contains(deadline) else { return }
        request = UUID()
        busy = true
        defer { busy = false }
        do {
            let saved = try await model.api.followUp(on: message, provider: account.provider, account: account.accountId,
                                                   due: deadline, timeZone: timeZone.identifier)
            guard model.current else { return }
            tracking = [saved] + (tracking ?? []).filter { $0.id != saved.id }
            self.message = nil
            problem = nil
        } catch {
            self.message = nil
            problem = "Couldn’t confirm this follow-up. Refresh before trying again. Check that this mailbox is enabled in Personal Insights."
        }
    }

    private func cancel(_ item: MailFollowUp) async {
        guard model.current, !busy, phase == .active else { return }
        request = UUID()
        busy = true
        defer { busy = false }
        do {
            try await model.api.cancelMailFollowUp(item)
            guard model.current else { return }
            tracking?.removeAll { $0.id == item.id }
            problem = nil
        } catch {
            problem = "Couldn’t confirm removal. Refresh before trying again."
        }
    }
}
