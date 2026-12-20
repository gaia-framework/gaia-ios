import GaiaSDK
import SwiftUI

extension InsightPreferences {
    var allowsDeskMailChecks: Bool {
        enabled && !paused && shadow != true && categories.contains("follow_up")
            && sources.contains { $0.hasPrefix("mail:") }
    }
}

private struct DeskBriefingChoice: Equatable {
    let mailbox: DeskAccount
    let zone: String
    let clock: String
    let hours: Int
    let weekdays: Bool

    var description: String {
        let cadence = weekdays ? "Weekdays" : "Every day"
        return "\(mailbox.name)\n\(cadence) at \(clock) · \(zone)\nUnread Inbox count from the last \(hours) hours."
    }
}

struct DeskMailBriefings: View {
    @ObservedObject var model: DeskModel
    @Environment(\.scenePhase) private var phase
    @State private var items: [MailBriefing]?
    @State private var preferences: InsightPreferences?
    @State private var selected = ""
    @State private var clock = "09:00"
    @State private var zone = ""
    @State private var hours = 12
    @State private var weekdays = true
    @State private var reviewing: DeskBriefingChoice?
    @State private var removing: MailBriefing?
    @State private var request = UUID()
    @State private var pending = false
    @State private var problem: String?

    private var available: [DeskAccount] {
        model.accounts.filter { account in
            account.canRead(.mail) && items?.contains {
                $0.provider == account.provider && $0.providerAccountId == account.accountId
            } != true
        }
    }

    private var choice: DeskBriefingChoice? {
        guard let mailbox = available.first(where: { $0.id == selected }),
              InsightTimeZone.resolve(zone) != nil, preferences?.allowsDeskMailChecks == true else { return nil }
        return DeskBriefingChoice(mailbox: mailbox, zone: zone, clock: clock, hours: hours, weekdays: weekdays)
    }

    var body: some View {
        Form {
            if let problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle")
                    Button("Refresh") { Task { await load() } }
                }
            }
            if let items {
                if !items.isEmpty {
                    Section("Your schedules") {
                        ForEach(items) { item in row(item) }
                    }
                }
                Section {
                    setup
                } header: {
                    Text("New briefing")
                } footer: {
                    Text("Personal Insights checks the unread count once per scheduled day. Only recent Inbox mail is counted. No message is sent or marked as read.")
                }
            } else if problem == nil {
                ProgressView("Loading schedules…")
            }
        }
        .navigationTitle("Inbox briefings")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .opacity(phase == .active && model.current ? 1 : 0)
        .disabled(pending)
        .refreshable { await load() }
        .task(id: phase) {
            reviewing = nil
            removing = nil
            if phase == .active { await load() }
        }
        .confirmationDialog("Schedule a private briefing?", isPresented: Binding(
            get: { reviewing != nil }, set: { if !$0 { reviewing = nil } }
        ), titleVisibility: .visible, presenting: reviewing) { approved in
            Button("Schedule briefing") { Task { await schedule(approved) } }
                .accessibilityIdentifier("desk.briefing.confirm")
            Button("Go back", role: .cancel) {}
        } message: { approved in
            Text(verbatim: approved.description)
        }
        .confirmationDialog("Stop these Inbox checks?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { item in
            Button("Remove schedule", role: .destructive) { Task { await remove(item) } }
                .accessibilityIdentifier("desk.briefing.remove")
            Button("Keep", role: .cancel) {}
        } message: { item in
            Text(verbatim: owner(item) + "\n" + cadence(item))
        }
    }

    @ViewBuilder private var setup: some View {
        if preferences?.shadow == true {
            Text("Turn off preview mode in Insights to schedule a briefing.")
        } else if preferences?.allowsDeskMailChecks != true {
            Text("Enable Personal Insights, Follow-ups and the mailbox source in Insights settings to schedule a briefing.")
        } else if !model.accounts.contains(where: { $0.canRead(.mail) }) {
            Text("Connect a mailbox and allow mail reading in Integrations.")
        } else if (items?.count ?? 0) >= 5 {
            Text("Five mailboxes are scheduled. Remove one schedule before adding another.")
        } else if available.isEmpty {
            Text("Each connected mailbox already has a schedule. Remove a schedule to choose a different time.")
        } else {
            Picker("Mailbox", selection: $selected) {
                Text("Choose account").tag("")
                ForEach(available) { mailbox in Text(verbatim: mailbox.name).tag(mailbox.id) }
            }
            .accessibilityIdentifier("desk.briefing.account")
            if !selected.isEmpty {
                InsightClock.picker("Check at", value: $clock)
                NavigationLink {
                    InsightTimeZonePicker(selection: $zone)
                } label: {
                    GaiaDetailLabel(title: "Time zone", value: zone)
                }
                Toggle("Weekdays only", isOn: $weekdays)
                Picker("Include unread mail from", selection: $hours) {
                    Text("Last 12 hours").tag(12)
                    Text("Last 24 hours").tag(24)
                }
                Button("Review schedule") { reviewing = choice }
                    .disabled(choice == nil || problem != nil)
                    .accessibilityIdentifier("desk.briefing.review")
            }
        }
    }

    private func owner(_ item: MailBriefing) -> String {
        let account = model.accounts.first { $0.provider == item.provider && $0.accountId == item.providerAccountId }
        return account?.name ?? item.provider.name + " · " + item.providerAccountId
    }

    private func cadence(_ item: MailBriefing) -> String {
        let days = item.weekdaysOnly ? "Weekdays" : "Every day"
        return "\(days) at \(item.localTime) · \(item.timeZone)\nLast \(item.lookbackHours) hours"
    }

    private func row(_ item: MailBriefing) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: owner(item)).font(.headline)
            Text(verbatim: cadence(item)).font(.subheadline).foregroundStyle(.secondary)
            if item.status == "available", let count = item.unread, count >= 0 {
                Text(item.partial == true ? "At least \(count) unread · Partial results" : "\(count) unread")
            } else if item.status == "scheduled" {
                Text("Scheduled · Waiting for the first check")
            } else {
                Label("Count unavailable. Check mailbox permissions.", systemImage: "exclamationmark.circle")
            }
            if let checked = item.checkedAt, let date = InsightClock.date(checked),
               let zone = InsightTimeZone.resolve(item.timeZone) {
                Text("Last checked \(InsightClock.zoned(date, in: zone))").font(.footnote).foregroundStyle(.secondary)
            }
            Button("Remove schedule", role: .destructive) { removing = item }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("desk.briefing.stop")
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func load() async {
        guard model.current, !pending else { return }
        let token = UUID()
        request = token
        do {
            let schedules = try await model.api.mailBriefings()
            let settings = try? await model.insights.preferences()
            guard request == token, model.current, !Task.isCancelled else { return }
            items = schedules
            preferences = settings
            if zone.isEmpty { zone = settings?.timeZone ?? TimeZone.current.identifier }
            if !available.contains(where: { $0.id == selected }) { selected = "" }
            problem = nil
        } catch {
            guard request == token, model.current, !Task.isCancelled else { return }
            items = nil
            preferences = nil
            problem = "Couldn’t load briefings. Check your connection and whether your server supports Inbox schedules."
        }
    }

    private func schedule(_ approved: DeskBriefingChoice) async {
        guard !pending, problem == nil, phase == .active, model.current, choice == approved else { return }
        pending = true
        request = UUID()
        defer { pending = false }
        do {
            let result = try await model.api.scheduleMailBriefing(
                provider: approved.mailbox.provider, account: approved.mailbox.accountId, timeZone: approved.zone,
                localTime: approved.clock, lookbackHours: approved.hours, weekdaysOnly: approved.weekdays
            )
            guard model.current else { return }
            selected = ""
            items = [result] + (items ?? []).filter { $0.id != result.id }
        } catch NetworkError.apiError(409, _, _), NetworkError.httpError(409, _) {
            problem = "The schedules changed on another device. Refresh before reviewing again."
        } catch {
            problem = "Couldn’t confirm the schedule. Check this mailbox in Personal Insights and refresh before trying again."
        }
    }

    private func remove(_ item: MailBriefing) async {
        guard model.current, !pending, phase == .active, items?.contains(item) == true else { return }
        pending = true
        request = UUID()
        defer { pending = false }
        do {
            try await model.api.cancelMailBriefing(item)
            guard model.current else { return }
            items?.removeAll { $0.id == item.id }
            problem = nil
        } catch {
            problem = "Couldn’t confirm removal. Refresh to check the current schedule."
        }
    }
}
