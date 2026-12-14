import GaiaSDK
import SwiftUI

struct InsightPreferencesView: View {
    @EnvironmentObject private var session: AppSessionStore
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @ObservedObject private var push = PushNotificationManager.shared
    @StateObject private var model: InsightPreferencesModel
    @State private var deleting = false
    @State private var disabling = false

    init(services: ServiceBundle) {
        _model = StateObject(wrappedValue: .init(api: services.insights))
    }

    var body: some View {
        Form {
            if phase == .active && model.isCurrent {
                if let error = model.error {
                    Section {
                        Text(error)
                        Button("Reload from server") { Task { model.clear(); await model.load() } }
                    }
                }
                if let notice = model.notice { Text(notice).accessibilityAddTraits(.isStaticText) }
                if let status = model.status {
                    if !status.available {
                        ContentUnavailableView("Unavailable on this server", systemImage: "lightbulb.slash")
                        if model.original?.enabled == true, let current = model.draft {
                            let draft = Binding(get: { model.draft ?? current }, set: { model.draft = $0 })
                            channels(draft, status)
                            sourceControls(draft)
                            if current.clarifyDates != nil { dateQuestions(draft, available: false) }
                            Section {
                                Button("Turn off and revoke source access", role: .destructive) {
                                    disabling = true
                                }
                            } footer: {
                                Text("This removes retained insights. Your source conversations and memories are kept.")
                            }
                        }
                    } else if let current = model.draft {
                        let draft = Binding(get: { model.draft ?? current }, set: { model.draft = $0 })
                        options(draft)
                        if current.enabled {
                            sourceControls(draft)
                            topics(draft)
                            if current.clarifyDates != nil { dateQuestions(draft, available: true) }
                            channels(draft, status)
                            schedule(draft)
                            personalization(draft, status)
                            if let limit = current.effectiveModelLimit(on: status), let ceiling = status.modelRequestCeiling {
                                modelBudget(draft, limit: limit, ceiling: ceiling)
                            }
                        }
                        health(status)
                        diagnostics
                        sectionForDeletion
                    }
                }
                if model.busy { ProgressView("Updating settings…") }
            }
        }
        .privacySensitive()
        .gaiaReadableListContent()
        .disabled(model.busy)
        .navigationTitle("Proactive Intelligence")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if model.original?.enabled == true && model.draft?.enabled == false {
                        disabling = true
                    } else {
                        Task { await model.save(session: session) }
                    }
                }
                    .accessibilityIdentifier("insights.save")
                    .disabled(!model.changed || model.busy)
            }
        }
        .alert("Turn off Insights on every device?", isPresented: $disabling) {
            Button("Turn off and remove insights", role: .destructive) {
                model.prepareDisable()
                Task { await model.save(session: session) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes saved insights, revokes access and stops alerts. Chats, memories, tasks and automations stay in place. To keep your choices, cancel and use Pause checks and alerts.")
        }
        .task(id: phase) {
            if phase == .background { model.clear() }
            if phase == .active {
                if model.draft == nil { await model.load() }
                await push.refreshAuthorizationStatus()
            }
        }
        .onChange(of: session.insightPolicyRefreshID) {
            guard phase == .active else { return }
            Task { await model.revalidate() }
        }
    }

    private func options(_ prefs: Binding<InsightPreferences>) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 5) {
                Label("Your private inbox", systemImage: "lock.fill").font(.headline)
                Text("Updates appear in More → Insights without starting a new chat. Project and assistant updates stay in their own inboxes.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            Toggle("Enable Insights", isOn: prefs.enabled)
                .accessibilityIdentifier("insights.enabled")
            if prefs.wrappedValue.enabled {
                Toggle("Pause checks and alerts", isOn: prefs.paused)
                    .accessibilityIdentifier("insights.pause")
            }
        } footer: {
            if prefs.wrappedValue.enabled {
                Text(prefs.wrappedValue.paused
                     ? "Your choices are kept. Turn pause off and save to resume on all devices."
                     : "Pause to keep your choices. Turning off removes saved insights. Save applies changes on all devices.")
            } else if model.original?.enabled == true {
                Text("Saving will remove your insights and source access. To pause instead, turn Insights back on and choose Pause checks and alerts.")
            } else {
                Text("Enable Insights to choose sources and delivery. Save to apply changes on all devices.")
            }
        }
    }

    private func personalization(_ prefs: Binding<InsightPreferences>, _ status: InsightsStatus) -> some View {
        Section {
            Toggle("Learn from feedback", isOn: prefs.personalize)
            Toggle("Model ranking and reviewed runs", isOn: prefs.model)
                .disabled(!status.modelEnabled && !prefs.wrappedValue.model)
            Toggle("Allow investigations", isOn: prefs.investigate)
                .disabled((!status.actionsEnabled || !prefs.wrappedValue.sources.contains("recall")) && !prefs.wrappedValue.investigate)
            if prefs.wrappedValue.semantic != nil {
                Toggle("Semantic search for investigations", isOn: Binding(
                    get: { prefs.wrappedValue.semantic == true },
                    set: { prefs.wrappedValue.semantic = $0 }
                ))
                .disabled((!prefs.wrappedValue.investigate || !prefs.wrappedValue.sources.contains("recall")) && prefs.wrappedValue.semantic != true)
            }
        } header: {
            Text("Personalization and investigations")
        } footer: {
            Text("Ranking sends short titles to the configured model. Model-assisted runs need a separate review. Investigations require Conversation recall under Sources and access. Semantic search may send a private search phrase to an embedding provider.")
        }
    }

    private func modelBudget(_ prefs: Binding<InsightPreferences>, limit: Int, ceiling: Int) -> some View {
        let requests = Binding<Int>(get: { min(max(prefs.wrappedValue.dailyModelLimit ?? ceiling, 0), ceiling) },
                                    set: { prefs.wrappedValue.dailyModelLimit = min(max($0, 0), ceiling) })
        return Section {
            Stepper(value: requests, in: 0...ceiling) {
                LabeledContent("Requests per day", value: String(limit))
            }
            .disabled(ceiling == 0)
            .accessibilityIdentifier("insights.model.limit")
            if ceiling > 0 {
                Button(limit == 0 ? "Use server maximum (\(ceiling))" : "Block model requests") {
                    requests.wrappedValue = limit == 0 ? ceiling : 0
                }
                .accessibilityIdentifier("insights.model.preset")
            }
        } header: {
            Text("Daily Insights model limit")
        } footer: {
            Text("Your server allows up to \(ceiling) requests per day. Zero blocks model requests for Insights, including semantic searches. Regular chat is unaffected.")
        }
    }

    private func sourceControls(_ prefs: Binding<InsightPreferences>) -> some View {
        Section {
            DisclosureGroup {
                if model.sources.isEmpty && prefs.wrappedValue.sources.isEmpty {
                    Text("No eligible sources are available.").foregroundStyle(.secondary)
                }
                ForEach(model.sources) { source in
                    Toggle(isOn: membership(source.id, in: prefs.sources)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(source.label)
                            Text(source.description).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .disabled((source.kind == "unavailable" || model.status?.available != true) &&
                              !prefs.wrappedValue.sources.contains(source.id))
                }
                ForEach(Array(prefs.wrappedValue.sources.enumerated()), id: \.element) { index, id in
                    if !model.sources.contains(where: { $0.id == id }) {
                        Button("Remove unavailable source \(index + 1)", role: .destructive) {
                            prefs.wrappedValue.sources.removeAll { $0 == id }
                        }
                    }
                }
            } label: {
                Label("Sources and access (\(prefs.wrappedValue.sources.count))", systemImage: "checklist")
            }
            .accessibilityIdentifier("insights.sources")
        } header: {
            Text("What GAIA checks")
        } footer: {
            Text(model.original?.enabled != true || model.original?.paused == true
                 ? "Save after enabling or resuming to see connected sources. Choose each project and assistant separately. Fresh chats and calls are excluded."
                 : "Choose each source, project and assistant separately. Fresh chats and calls are excluded. Turn a source off and save to revoke access.")
        }
    }

    private func topics(_ prefs: Binding<InsightPreferences>) -> some View {
        let known = ["commitment", "dependency", "meeting", "follow_up", "failure", "trend",
                     "automation", "conflict", "device", "recommendation"]
        let extra = prefs.wrappedValue.categories.filter { !known.contains($0) }
        return Section {
            DisclosureGroup("Topics (\(prefs.wrappedValue.categories.count))") {
                ForEach(known + extra, id: \.self) { name in
                    Toggle(name == "commitment" ? "Commitments" : name.replacingOccurrences(of: "_", with: " ").capitalized,
                           isOn: membership(name, in: prefs.categories))
                }
            }
        }
    }

    private func dateQuestions(_ prefs: Binding<InsightPreferences>, available: Bool) -> some View {
        let hasAccess = prefs.wrappedValue.sources.contains("learned") &&
            prefs.wrappedValue.categories.contains("commitment")
        let revoking = available && !hasAccess && prefs.wrappedValue.clarifyDates == true
        let accessHint: String
        if revoking {
            accessHint = "Saving without both Learned memory and Commitments will turn off date questions."
        } else if available && !hasAccess {
            accessHint = "Select Learned memory under Sources and access and Commitments under Topics first."
        } else {
            accessHint = "Requires Learned memory and the Commitments topic."
        }
        return Section {
            Toggle("Ask about missing dates", isOn: Binding(
                get: { prefs.wrappedValue.clarifyDates == true && !revoking },
                set: { prefs.wrappedValue.clarifyDates = $0 }
            ))
            .accessibilityIdentifier("insights.clarifyDates")
            .disabled(available ? !hasAccess : prefs.wrappedValue.clarifyDates != true)
        } header: {
            Text("In chats and calls")
        } footer: {
            Text("If a commitment has a time but no day, GAIA can ask which day you mean in the same chat or call. No notification is sent. Fresh chats and calls are excluded.\n\n\(accessHint)")
        }
    }

    private func membership(_ key: String, in keys: Binding<[String]>) -> Binding<Bool> {
        Binding(get: { keys.wrappedValue.contains(key) }, set: { enabled in
            keys.wrappedValue.removeAll { $0 == key }
            if enabled { keys.wrappedValue.append(key) }
        })
    }

    private func channels(_ prefs: Binding<InsightPreferences>, _ status: InsightsStatus) -> some View {
        Section {
            if status.available {
                Picker("Initiative", selection: prefs.level) {
                    Text("Briefing only").tag("minimal")
                    Text("Balanced").tag("balanced")
                    Text("Proactive").tag("proactive")
                    Text("Custom").tag("custom")
                }
            }
            Toggle("In-app alerts", isOn: prefs.toast)
                .accessibilityIdentifier("insights.toast")
                .disabled(!status.allowsNotifications && !prefs.wrappedValue.toast)
            Toggle("Push notifications", isOn: prefs.push)
                .disabled((!status.allowsNotifications || push.availability != .available) && !prefs.wrappedValue.push)
            if !status.allowsNotifications {
                Text("This server has paused alerts and push notifications. You can still turn them off.").font(.footnote)
            } else if push.availability == .available && push.authorizationStatus == .denied {
                Button("Open iOS notification settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            } else if push.availability != .available {
                Text("Push is unavailable on this device. Your inbox still works.").font(.footnote)
            }
            Toggle("Offer updates during voice calls", isOn: prefs.voice)
                .disabled(!status.allowsVoice && !prefs.wrappedValue.voice)
            if !status.allowsVoice {
                Text("This server has paused voice offers. You can still turn them off.").font(.footnote)
            }
        } header: {
            Text("Personal delivery")
        } footer: {
            Text("Leave these switches off for inbox only. Eligible alerts appear under the bell. Push also notifies your device. In a private call, GAIA can offer an update without reading it aloud.")
        }
    }

    private func schedule(_ prefs: Binding<InsightPreferences>) -> some View {
        Section {
            Stepper("Daily alert limit: \(prefs.wrappedValue.dailyLimit)", value: prefs.dailyLimit, in: 0...100)
            if prefs.wrappedValue.dailyLimit == 0 {
                Text("Zero keeps updates in your inbox.").font(.footnote)
            }
            Picker("Time zone", selection: prefs.timeZone) {
                ForEach(Array(Set(TimeZone.knownTimeZoneIdentifiers + ["UTC", prefs.wrappedValue.timeZone])).sorted(),
                        id: \.self) { Text($0).tag($0) }
            }
            InsightClock.picker("Quiet from", value: prefs.quietStart)
            InsightClock.picker("Until", value: prefs.quietEnd)
            Toggle("Daily briefing", isOn: Binding(
                get: { prefs.wrappedValue.briefingTime != nil },
                set: { prefs.wrappedValue.briefingTime = $0 ? "09:00" : nil }
            ))
            if let value = prefs.wrappedValue.briefingTime {
                InsightClock.picker("Briefing time", value: Binding(
                    get: { prefs.wrappedValue.briefingTime ?? value }, set: { prefs.wrappedValue.briefingTime = $0 }
                ))
            }
        } header: {
            Text("Schedule and quiet hours")
        } footer: {
            Text("Open Briefing in Insights anytime. A daily briefing alert needs in-app alerts or push. Matching start and end times turn quiet hours off.")
        }
    }

    private func health(_ status: InsightsStatus) -> some View {
        Section("Service") {
            LabeledContent("Worker", value: status.shadow ? "Evaluation only" : status.running ? "Running" : "Delayed")
            if let age = status.oldestDueSeconds {
                LabeledContent("Oldest due check", value: Duration.seconds(age).formatted(.units(allowed: [.hours, .minutes, .seconds])))
            }
            LabeledContent("Model analysis", value: status.modelEnabled ? "Available" : "Unavailable")
            LabeledContent("Reviewed actions", value: status.actionsEnabled ? "Available" : "Unavailable")
        }
    }

    private var diagnostics: some View {
        Section("Recent checks") {
            if let report = model.diagnostics {
                LabeledContent("Last check", value: report.lastSweepAt.map(InsightClock.display) ?? "No check recorded")
                if report.staleLease {
                    Label("A check stalled. The worker will retry.", systemImage: "clock.badge.exclamationmark")
                }
                LabeledContent("Pending", value: String(report.pending))
                LabeledContent("Model requests", value: String(report.modelRequests))
                LabeledContent("Interruptions", value: String(report.interruptions))
                if !report.sources.isEmpty {
                    DisclosureGroup("Source status") {
                        ForEach(report.sources) { entry in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(model.sources.first { $0.id == entry.source }?.label ?? "Unavailable source")
                                    .font(.headline)
                                Text("\(diagnosticLabel(entry.status)) · \(InsightClock.display(entry.checkedAt))")
                                    .font(.subheadline)
                                if let retry = entry.retryAt {
                                    Text("Next retry \(InsightClock.display(retry))").font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            } else {
                Text("Check details are unavailable on this server.").foregroundStyle(.secondary)
            }
            Button("Refresh check details") { Task { await model.refreshDiagnostics() } }
        }
    }

    private func diagnosticLabel(_ status: String) -> String {
        switch status {
        case "ok": "Checked"
        case "incomplete": "Partial results"
        case "blocked": "Check account access"
        case "rate_limited": "Rate limited"
        case "timeout": "Timed out"
        default: "Unavailable"
        }
    }

    private var sectionForDeletion: some View {
        Section {
            Button("Clear insight history", role: .destructive) { deleting = true }
                .confirmationDialog("Clear insights for every project and assistant?", isPresented: $deleting,
                                    titleVisibility: .visible) {
                    Button("Clear history", role: .destructive) {
                        Task { await model.clearHistory(session: session) }
                    }
                } message: {
                    Text("This can’t be undone. Conversations, memories and separate tasks and automations are kept.")
                }
        }
    }
}

extension InsightClock {
    static func picker(_ label: String, value: Binding<String>) -> some View {
        // Use a fixed calendar day to keep local wall times stable across today's DST transition.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let selection = Binding<Date>(get: {
            let parts = value.wrappedValue.split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2 else { return .init(timeIntervalSince1970: 0) }
            return Date(timeIntervalSince1970: TimeInterval(parts[0] * 3600 + parts[1] * 60))
        }, set: { date in
            value.wrappedValue = String(format: "%02d:%02d", calendar.component(.hour, from: date),
                                         calendar.component(.minute, from: date))
        })
        return DatePicker(label, selection: selection, displayedComponents: .hourAndMinute)
            .environment(\.timeZone, calendar.timeZone)
    }
}
