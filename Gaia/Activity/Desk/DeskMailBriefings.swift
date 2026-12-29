import GaiaSDK
import SwiftUI

extension InsightPreferences {
    var allowsDeskMailChecks: Bool {
        enabled && !paused && shadow != true && categories.contains("follow_up")
            && sources.contains { $0.hasPrefix("mail:") }
    }
}

enum DeskMailTime {
    /// A saved timestamp is an instant. If its named zone is unavailable, show explicit UTC.
    static func timestamp(_ value: String, in identifier: String) -> String {
        guard let date = InsightClock.date(value) else { return "Time unavailable" }
        let zone = InsightTimeZone.resolve(identifier) ?? TimeZone(secondsFromGMT: 0)!
        return timestamp(date, in: zone)
    }

    static func timestamp(_ date: Date, in zone: TimeZone) -> String {
        // The local time alone repeats during the fall daylight-saving transition.
        if zone.identifier == "GMT" || zone.identifier == "UTC" {
            return InsightClock.zoned(date, in: zone)
        }
        return DeskItem.localTimestamp(date, zone: zone) + " · " + zone.identifier
    }

    /// A briefing is a local wall time. Match the clock picker without a device-zone conversion.
    static func clock(_ value: String) -> String {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let hour = Int(parts[0]), (0...23).contains(hour),
              let minute = Int(parts[1]), (0...59).contains(minute) else { return value }
        var format = Date.FormatStyle(date: .omitted, time: .shortened)
        format.timeZone = TimeZone(secondsFromGMT: 0)!
        return Date(timeIntervalSince1970: TimeInterval(hour * 3600 + minute * 60)).formatted(format)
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
        return "\(mailbox.name)\n\(cadence) at \(DeskMailTime.clock(clock)) · \(zone)\nUnread Inbox count from the last \(hours) hours."
    }
}

struct DeskMailBriefings: View {
    @ObservedObject var model: DeskModel
    @Environment(\.scenePhase) private var phase
    @State private var items: [MailBriefing]?
    @State private var preferences: InsightPreferences?
    @State private var selected = ""
    @State private var clock = "09:00"
    @State private var chosenZone: String?
    @State private var hours = 12
    @State private var weekdays = true
    @State private var reviewing: DeskBriefingChoice?
    @State private var removing: MailBriefing?
    @State private var request = UUID()
    @State private var pending = false
    @State private var loading = false
    @State private var problem: String?

    private var zone: String { chosenZone ?? preferences?.timeZone ?? "" }

    private var available: [DeskAccount] {
        model.accounts.filter { account in
            account.canRead(.mail) && items?.contains {
                $0.provider == account.provider && $0.providerAccountId == account.accountId
            } != true
        }
    }

    private var choice: DeskBriefingChoice? {
        guard !loading, problem == nil, let items, items.count < 5,
              let mailbox = available.first(where: { $0.id == selected }),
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
        .gaiaReadableListContent()
        .navigationTitle("Inbox briefings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if pending || (loading && items != nil) {
                ToolbarItem(placement: .primaryAction) {
                    ProgressView().accessibilityLabel(pending ? "Updating schedule" : "Refreshing schedules")
                }
            }
        }
        .privacySensitive()
        .opacity(phase == .active && model.current ? 1 : 0)
        .disabled(pending || loading)
        .refreshable { await load() }
        .task(id: phase) {
            reviewing = nil
            removing = nil
            if phase == .active { await load() }
        }
        .alert("Schedule a private briefing?", isPresented: Binding(
            get: { reviewing != nil }, set: { if !$0 { reviewing = nil } }
        ), presenting: reviewing) { approved in
            Button("Schedule briefing") { Task { await schedule(approved) } }
                .accessibilityIdentifier("desk.briefing.confirm")
            Button(dismissing: "Go back", role: .cancel)
        } message: { approved in
            Text(verbatim: approved.description)
        }
        .alert("Stop these Inbox checks?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { item in
            Button("Remove schedule", role: .destructive) { Task { await remove(item) } }
                .accessibilityIdentifier("desk.briefing.remove")
            Button(dismissing: "Keep", role: .cancel)
        } message: { item in
            Text(verbatim: owner(item) + "\n" + cadence(item))
        }
    }

    @ViewBuilder private var setup: some View {
        if preferences == nil {
            Label("Couldn’t check Personal Insights settings.", systemImage: "exclamationmark.triangle")
            Button("Try again") { Task { await load() } }
        } else if preferences?.shadow == true {
            Text("Turn off preview mode in Insights to schedule a briefing.")
        } else if preferences?.allowsDeskMailChecks != true {
            Text("Enable Personal Insights, Follow-ups and the mailbox source in Insights settings to schedule a briefing.")
        } else if (items?.count ?? 0) >= 5 {
            Text("Five mailboxes are scheduled. Remove one schedule before adding another.")
        } else if available.isEmpty && model.loading {
            ProgressView("Checking connected accounts…")
        } else if available.isEmpty && model.partial {
            Text("Some mailboxes are unavailable. Return to Desk and pull to refresh.")
        } else if !model.accounts.contains(where: { $0.canRead(.mail) }) {
            Text("Connect a mailbox and allow mail reading in Integrations.")
        } else if available.isEmpty {
            Text("Each connected mailbox already has a schedule. Remove a schedule to choose a different time.")
        } else {
            DeskAccountPicker(title: "Mailbox", accounts: available, selection: $selected)
            .accessibilityIdentifier("desk.briefing.account")
            if available.contains(where: { $0.id == selected }) {
                InsightClock.picker("Check at", value: $clock)
                NavigationLink {
                    InsightTimeZonePicker(selection: Binding(get: { zone }, set: { chosenZone = $0 }))
                } label: {
                    GaiaDetailLabel(title: "Time zone", value: InsightTimeZone.resolve(zone) == nil ? "Choose a time zone" : zone)
                }
                Toggle("Weekdays only", isOn: $weekdays)
                Picker("Include unread mail from", selection: $hours) {
                    Text("Last 12 hours").tag(12)
                    Text("Last 24 hours").tag(24)
                }
                Button("Review schedule") { reviewing = choice }
                    .disabled(choice == nil)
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
        return "\(days) at \(DeskMailTime.clock(item.localTime)) · \(item.timeZone)\nLast \(item.lookbackHours) hours"
    }

    private func row(_ item: MailBriefing) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: owner(item)).font(.headline).accessibilityAddTraits(.isHeader)
            Text(verbatim: cadence(item)).font(.subheadline).foregroundStyle(.secondary)
            if item.status == "available", let count = item.unread, count >= 0 {
                Text(item.partial == true ? "At least \(count) unread · Partial results" : "\(count) unread")
            } else if item.status == "scheduled" {
                Text("Scheduled · Waiting for the first check")
            } else {
                Label("Count unavailable. Check mailbox permissions.", systemImage: "exclamationmark.circle")
            }
            if let checked = item.checkedAt {
                Text("Last checked \(DeskMailTime.timestamp(checked, in: item.timeZone))")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button(role: .destructive) { removing = item } label: {
                Text("Remove schedule").frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(problem != nil)
            .accessibilityValue(Text(verbatim: owner(item)))
            .accessibilityIdentifier("desk.briefing.stop")
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func load() async {
        guard model.current, !pending else { return }
        let token = UUID()
        request = token
        loading = true
        defer { if request == token { loading = false } }
        do {
            let schedules = try await model.api.mailBriefings()
            let settings = try? await model.insights.preferences()
            guard request == token, model.current, !Task.isCancelled else { return }
            items = schedules
            preferences = settings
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
        guard model.current, !pending, !loading, problem == nil, phase == .active, items?.contains(item) == true else { return }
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
