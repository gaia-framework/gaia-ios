import GaiaSDK
import SwiftUI

private struct DeskFollowUpChoice: Equatable {
    let account: DeskAccount
    let message: DeskEntry
    let deadline: Date
    let zone: String
}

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
    @State private var reviewing: DeskFollowUpChoice?
    @State private var busy = false
    @State private var loading = false
    @State private var problem: String?

    private var allowed: [DeskAccount] { model.accounts.filter { $0.canRead(.mail) } }
    private var account: DeskAccount? { allowed.first { $0.id == selection } }

    private var enabled: Bool { settings?.allowsDeskMailChecks == true }

    private var timeZone: TimeZone? { settings.flatMap { InsightTimeZone.resolve($0.timeZone) } }

    private var range: ClosedRange<Date> {
        let now = Date()
        return now...now.addingTimeInterval(90 * 86_400)
    }

    private var choice: DeskFollowUpChoice? {
        guard enabled, !loading, problem == nil, let account, let message, message.canTrackReply,
              let zone = settings?.timeZone, timeZone != nil, range.contains(deadline) else { return nil }
        return DeskFollowUpChoice(account: account, message: message, deadline: deadline, zone: zone)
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
        .gaiaReadableListContent()
        .disabled(busy || loading)
        .navigationTitle("Mail follow-ups")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if busy || (loading && tracking != nil) {
                ToolbarItem(placement: .primaryAction) {
                    ProgressView().accessibilityLabel(busy ? "Updating follow-up" : "Refreshing follow-ups")
                }
            }
        }
        .privacySensitive()
        .opacity(phase == .active && model.current ? 1 : 0)
        .refreshable { await load() }
        .task(id: phase) {
            reviewing = nil
            stop = nil
            if phase == .active { await load() }
        }
        .alert("Check this thread for a reply?", isPresented: Binding(
            get: { reviewing != nil }, set: { if !$0 { reviewing = nil } }
        ), presenting: reviewing) { approved in
            Button("Start follow-up") { Task { await start(approved) } }
            Button(dismissing: "Go back", role: .cancel)
        } message: { approved in
            Text(verbatim: summary(approved))
        }
        .alert("Remove this follow-up?", isPresented: Binding(
            get: { stop != nil }, set: { if !$0 { stop = nil } }
        ), presenting: stop) { item in
            Button("Remove follow-up", role: .destructive) { Task { await cancel(item) } }
                .accessibilityIdentifier("desk.stopfollowup")
            Button(dismissing: "Keep", role: .cancel)
        } message: { item in
            Text(verbatim: "\(owner(item))\nReply from \(item.expectedEmail)\nDue \(due(item))\nNo message will be changed.")
        }
    }

    private func summary(_ approved: DeskFollowUpChoice) -> String {
        let recipient = approved.message.followUpEmail ?? ""
        guard let zone = InsightTimeZone.resolve(approved.zone) else { return "Time zone unavailable" }
        let due = DeskMailTime.timestamp(approved.deadline, in: zone)
        return [approved.account.name, approved.message.title, "Reply from \(recipient)", "Check by \(due)"].joined(separator: "\n")
    }

    private var setup: some View {
        Section {
            if settings == nil {
                Label("Couldn’t check Personal Insights settings.", systemImage: "exclamationmark.triangle")
                Button("Try again") { Task { await load() } }
            } else if settings?.shadow == true {
                Text("Turn off preview mode in Insights to start checking for replies.")
            } else if !enabled {
                Text("Enable Personal Insights, Follow-ups and the mailbox source in Insights settings to track a reply.")
            } else if timeZone == nil {
                Label("Choose a supported time zone in Insights settings, then refresh.", systemImage: "exclamationmark.triangle")
            } else if allowed.isEmpty && model.loading {
                ProgressView("Checking connected accounts…")
            } else if allowed.isEmpty && model.partial {
                Text("Some mailboxes are unavailable. Return to Desk and pull to refresh.")
            } else if allowed.isEmpty {
                Text("Connect a mailbox and allow mail reading in Integrations.")
            } else {
                DeskAccountPicker(title: "Mailbox", accounts: allowed, selection: $selection)
                .accessibilityIdentifier("desk.mailbox")
                .onChange(of: selection) { message = nil }
                if let account {
                    NavigationLink(message == nil ? "Choose a sent message" : "Change message") {
                        DeskLookup(model: model, source: .mail, account: account, sentOnly: true) { owner, entry in
                            guard owner == self.account, entry.canTrackReply else { return }
                            message = entry
                        }
                    }
                    if let message, let recipient = message.followUpEmail, let timeZone {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: message.title).font(.headline)
                            Text("Reply from").font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: recipient).fixedSize(horizontal: false, vertical: true)
                        }
                        deadlinePicker(in: timeZone)
                        Button("Review follow-up") { reviewing = choice }.disabled(choice == nil)
                    }
                }
            }
        } header: {
            Text("Check for a reply")
        } footer: {
            Text("Choose one sent message and a deadline within 90 days. Personal Insights can check for the recipient’s reply. Nothing is sent.")
        }
    }

    private func deadlinePicker(in zone: TimeZone) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Check by").accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                DatePicker("Check by", selection: $deadline, in: range)
                    .labelsHidden().fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 8) {
                    DatePicker("Check date", selection: $deadline, in: range, displayedComponents: .date)
                        .labelsHidden()
                    DatePicker("Check time", selection: $deadline, in: range, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                }
            }
            .datePickerStyle(.compact)
            .environment(\.timeZone, zone)
            Text(verbatim: settings?.timeZone ?? zone.identifier)
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func owner(_ item: MailFollowUp) -> String {
        let account = model.accounts.first { $0.provider == item.provider && $0.accountId == item.providerAccountId }
        return account?.name ?? item.provider.name + " · " + item.providerAccountId
    }

    private func due(_ item: MailFollowUp) -> String {
        DeskMailTime.timestamp(item.dueAt, in: item.timeZone)
    }

    private func row(_ item: MailFollowUp) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: item.expectedEmail).font(.headline).accessibilityAddTraits(.isHeader)
            Text(verbatim: owner(item)).foregroundStyle(.secondary)
            Text(status(item.status))
            Text("Due \(due(item))").font(.footnote)
            if let checked = item.checkedAt {
                Text("Last checked \(DeskMailTime.timestamp(checked, in: item.timeZone))")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let account = model.accounts.first(where: {
                $0.provider == item.provider && $0.accountId == item.providerAccountId && $0.canRead(.mail)
            }) {
                DeskMessageLink(model: model, account: account, messageID: item.messageId)
            }
            Button(role: .destructive) { stop = item } label: {
                Text("Remove follow-up").frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(problem != nil)
            .accessibilityValue(Text(verbatim: "\(item.expectedEmail), \(owner(item)), \(due(item))"))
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

    private func load() async {
        guard model.current, !busy else { return }
        let token = UUID()
        request = token
        loading = true
        defer { if request == token { loading = false } }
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

    private func start(_ approved: DeskFollowUpChoice) async {
        guard !busy, phase == .active, model.current, choice == approved else { return }
        request = UUID()
        busy = true
        defer { busy = false }
        do {
            let saved = try await model.api.followUp(
                on: approved.message, provider: approved.account.provider, account: approved.account.accountId,
                due: approved.deadline, timeZone: approved.zone
            )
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
        guard model.current, !busy, !loading, problem == nil, phase == .active, tracking?.contains(item) == true else { return }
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
