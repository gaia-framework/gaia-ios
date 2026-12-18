import GaiaSDK
import SwiftUI

struct InsightDetailView: View {
    @EnvironmentObject private var session: AppSessionStore
    @EnvironmentObject private var settings: SettingsManager
    @Environment(\.scenePhase) private var phase
    @StateObject private var model: InsightDetailModel
    @EnvironmentObject private var router: AppRouter
    @State private var appointment: Insight?
    @State private var access: DelegationCapabilities?
    @State private var snooze = Date()
    @State private var muting = false
    @State private var refreshQueued = false
    @State private var pendingChat: AppRouter.ConversationDestination?
    @State private var submittedChat: AppRouter.ConversationDestination?
    private let services: ServiceBundle

    init(services: ServiceBundle, id: String, scope: InsightScope) {
        self.services = services
        _model = StateObject(wrappedValue: .init(api: services.insights, id: id, scope: scope))
    }

    private struct Refresh: Equatable {
        let items: UUID
        let policy: UUID
    }

    var body: some View {
        List {
            if phase == .active, model.isCurrent {
                if let error = model.error {
                    Section {
                        Text(error)
                        Button("Reload") { Task { await model.load() } }
                    }
                }
                if let receipt = model.receipt {
                    Section("Result · \(receipt.status.replacingOccurrences(of: "_", with: " ").capitalized)") {
                        Text(receipt.summary).textSelection(.enabled)
                        if let chat = receipt.conversationId { resultLink(chat, run: receipt.runId) }
                    }
                }
                if let item = model.item {
                    explanation(item)
                    if let delivery = item.delivery {
                        InsightDeliveryView(item: item, delivery: delivery, model: model)
                            .id(item.revision)
                            .disabled(model.busy)
                    }
                    evidence(item)
                    if let investigation = item.investigation, !investigation.isEmpty {
                        Section {
                            Text(verbatim: investigation).textSelection(.enabled)
                        } header: {
                            Label("Background investigation", systemImage: "text.magnifyingglass")
                        } footer: {
                            Text("Read-only review. Check the evidence before acting.")
                        }
                    }
                    history(item)
                    controls(item)
                    activity(item)
                }
                if model.busy && model.item == nil {
                    ProgressView("Verifying…").frame(maxWidth: .infinity, minHeight: 88)
                }
            }
        }
        .gaiaReadableListContent()
        .privacySensitive()
        .task(id: phase) {
            guard phase == .active else { withdraw(); return }
            await model.load()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                if !model.busy { await model.load() }
            }
        }
        .onChange(of: Refresh(items: session.insightsRefreshID, policy: session.insightPolicyRefreshID)) { old, new in
            // Consent and content changes can arrive together. Withdraw first, then verify once.
            if old.policy != new.policy { withdraw() }
            guard phase == .active else { return }
            // A change event can arrive before the POST receipt on this same device.
            if model.busy { refreshQueued = true; return }
            Task { await model.load() }
        }
        .onChange(of: model.busy) {
            if !model.busy, refreshQueued, phase == .active {
                refreshQueued = false
                Task { await model.load() }
            }
        }
        .refreshable { if !model.busy { await model.load() } }
        .navigationDestination(item: $submittedChat) { chat in
            ProjectChatDestination(services: services, chatID: chat.id, authority: model.authority,
                                   pendingRunID: chat.runId)
        }
        .onChange(of: model.plannableAppointment?.revision) { appointment = nil }
        .task(id: model.plannableAppointment?.revision) {
            access = nil
            guard let revision = model.plannableAppointment?.revision else { return }
            let result = try? await services.activity.capabilities()
            guard !Task.isCancelled, phase == .active, model.plannableAppointment?.revision == revision else { return }
            access = result
        }
        .sheet(item: $appointment) { value in
            if model.plannableAppointment?.revision == value.revision, let access {
                NavigationStack {
                    DelegationEditor(services: services, capabilities: access, scope: .personal, sources: [],
                                     destination: "Personal", appointment: value) { id in
                        appointment = nil
                        router.activityRequest = AppRouter.activityTarget(id: id, href: nil, frontend: ServerProfile.current?.frontend)
                    }
                }
            }
        }
        .sheet(item: $model.discussion, onDismiss: {
            if model.isCurrent { submittedChat = pendingChat }
            pendingChat = nil
        }) { review in
            InsightDiscussionEditor(review: review, model: model) { result in
                pendingChat = .init(id: result.conversationId, runId: result.runId, approvalRequestId: nil)
            }
        }
        .sheet(item: $model.preview) { preview in
            let confirmation = InsightConfirmation(action: model.previewAction)
            NavigationStack {
                List {
                    Section {
                        Text(preview.title).font(.headline)
                        if model.previewAction == "create_reminder",
                           let parts = reminderDetails(preview.description) {
                            Label(parts.when, systemImage: "bell")
                            Text(parts.summary)
                            DisclosureGroup("Exact reminder parameters") {
                                Text(verbatim: parts.parameters)
                                    .font(.system(.footnote, design: .monospaced))
                                    .textSelection(.enabled)
                            }
                        } else {
                            Text(preview.description)
                        }
                        Text("Expires \(InsightClock.display(preview.expiresAt))").font(.footnote)
                    }
                    Section {
                        if let explanation = confirmation.explanation {
                            Text(explanation).font(.subheadline)
                        }
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Button(confirmation.rawValue) {
                                Task {
                                    await model.confirm(preview)
                                    session.invalidateInsights()
                                }
                            }
                            .disabled(model.busy || model.clock?.isCurrent(preview.expiresAt) != true)
                        }
                    }
                }
                .navigationTitle("Review action")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.preview = nil } } }
            }
        }
    }

    /// Format the server's exact scheduled instant. Keep the full description for unknown payloads.
    private func reminderDetails(_ description: String) -> (when: String, summary: String, parameters: String)? {
        guard let boundary = description.range(of: "\n\n{") else { return nil }
        let raw = String(description[description.index(before: boundary.upperBound)...])
        guard let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              let schedule = object["schedule"] as? [String: Any],
              let dueAt = schedule["dueAt"] as? String, let date = InsightClock.date(dueAt),
              let timeZone = schedule["timezone"] as? String, let zone = TimeZone(identifier: timeZone) else { return nil }
        return (InsightClock.display(date, in: zone) + " · " + timeZone, String(description[..<boundary.lowerBound]), raw)
    }

    @ViewBuilder private func history(_ item: Insight) -> some View {
        if let revisions = item.revisions, !revisions.isEmpty {
            Section {
                DisclosureGroup {
                    ForEach(Array(revisions.enumerated()), id: \.offset) { _, revision in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(revision.reason.replacingOccurrences(of: "_", with: " ").capitalized)
                                .font(.subheadline.weight(.medium))
                            Text("Revision \(revision.revision) · \(InsightClock.display(revision.at))")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3)
                        .accessibilityElement(children: .combine)
                    }
                } label: {
                    Label("Change history", systemImage: "clock.arrow.circlepath")
                }
                .accessibilityIdentifier("insights.detail.revisions")
            }
        }
    }

    private func withdraw() {
        refreshQueued = false
        appointment = nil
        access = nil
        muting = false
        model.invalidate()
    }

    @ViewBuilder private func explanation(_ item: Insight) -> some View {
        Section(item.kindLabel) {
            if let label = item.highlightedPriority {
                Label(label, systemImage: "clock.badge.exclamationmark")
            } else if let priority = item.priority {
                LabeledContent("Priority", value: priority.capitalized)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: item.title).font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("insights.detail.title")
                if !item.summary.isEmpty && item.summary != item.title {
                    Text(verbatim: item.summary).textSelection(.enabled)
                }
            }
            .padding(.vertical, 4)
            if item.state == "active" {
                Button {
                    Task { await model.prepareDiscussion(model: settings.selectedModel) }
                } label: {
                    Label("Discuss with GAIA", systemImage: "bubble.left.and.bubble.right")
                }
                .accessibilityIdentifier("insights.discuss")
                .accessibilityHint("Review an editable message. A new chat is created only if you send.")
                .disabled(model.busy)
            }
            if let meeting = model.plannableAppointment, access?.permissions.isEmpty == false {
                Button("Plan around this appointment", systemImage: "calendar.badge.clock") { appointment = meeting }
                    .accessibilityIdentifier("activity.appointment")
                    .disabled(model.busy)
            }
            LabeledContent("Confidence", value: item.confidence)
            LabeledContent("Status", value: item.state.capitalized)
            if let until = item.snoozedUntil {
                LabeledContent("Snoozed until", value: InsightClock.display(until))
            }
        }
        Section("Why now?") {
            Text(item.why)
            if let due = item.confirmedDueAt.flatMap(InsightClock.date) {
                LabeledContent("Deadline", value: InsightClock.zoned(due, in: model.reminderZone ?? .current))
            }
            if let note = item.planningNote, !note.isEmpty {
                Label { Text(verbatim: note) } icon: { Image(systemName: "calendar.badge.clock") }
                    .accessibilityIdentifier("insights.planning.note")
            }
            LabeledContent("Last verified", value: InsightClock.display(item.verifiedAt))
            if let expiry = InsightClock.date(item.expiresAt) {
                LabeledContent("Insight expires", value: InsightClock.zoned(expiry, in: model.reminderZone ?? .current))
            }
        }
    }

    private func evidence(_ item: Insight) -> some View {
        Section("Evidence") {
            ForEach(Array(item.evidence.enumerated()), id: \.offset) { _, source in
                VStack(alignment: .leading, spacing: 8) {
                    Text(source.label).font(.headline)
                    Text(source.excerpt).textSelection(.enabled)
                    Text(InsightClock.display(source.observedAt)).font(.footnote).foregroundStyle(.secondary)
                    if let chat = source.conversationId {
                        NavigationLink(source.messageId == nil ? "Open conversation" : "Open source message") {
                            ProjectChatDestination(services: services, chatID: chat, authority: model.authority,
                                                   sourceMessageID: source.messageId)
                        }
                    } else if let value = source.url, let url = URL(string: value),
                              url.scheme == "https", url.user == nil, url.password == nil, let host = url.host {
                        Link("Open \(host)", destination: url)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    @ViewBuilder private func activity(_ item: Insight) -> some View {
        if let rows = item.activity, !rows.isEmpty {
            Section("Insights checks") {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, entry in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(actionLabel(entry.action)).font(.headline)
                        Text("\(entry.status.replacingOccurrences(of: "_", with: " ").capitalized) · \(InsightClock.display(entry.at))")
                            .font(.footnote).foregroundStyle(.secondary)
                        if let chat = entry.conversationId { resultLink(chat, run: entry.pendingRunID) }
                    }
                }
            }
        }
    }

    private func resultLink(_ id: String, run: String? = nil) -> some View {
        NavigationLink("Open chat") {
            ProjectChatDestination(services: services, chatID: id, authority: model.authority, pendingRunID: run)
        }
    }

    private func actionLabel(_ action: String) -> String {
        switch action {
        case "allow_checklist_refresh": "Allow automatic checklist updates"
        case "revoke_checklist_refresh": "Stop checklist updates"
        case "review_checklist": "View prepared checklist"
        case "delegate_checklist": "Start a private checklist run"
        case "refresh_checklist": "Checklist update"
        case "create_workflow_draft": "Prepare a workflow draft"
        case "create_reminder": "Request a reminder"
        case "create_watcher": "Request a Watcher"
        case "allow_report_refresh": "Allow automatic report updates"
        case "revoke_report_refresh": "Stop report updates"
        case "review_report": "View prepared report"
        case "refresh_report": "Report update"
        case "draft": "Prepare a draft"
        case "investigate": "Search related conversations"
        default: action.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    @ViewBuilder private func controls(_ item: Insight) -> some View {
        if item.state == "active" {
            if model.actionsAvailable && !item.actions.isEmpty {
                Section("Review before acting") {
                    ForEach(item.actions, id: \.self) { action in
                        if action == "create_reminder" && model.timedReminders {
                            if let clock = model.clock, let zone = model.reminderZone {
                                InsightReminderOptions(item: item, clock: clock, zone: zone) { timing, date in
                                    Task { await model.review(action, timing: timing, remindAt: date) }
                                }
                                .id(item.revision)
                            } else {
                                Text("Reload to verify your Insights time zone before requesting a reminder.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        } else {
                            Button(actionLabel(action) + "…") {
                                Task { await model.review(action) }
                            }
                        }
                    }
                }
                .disabled(model.busy)
            }
            Section("Manage") {
                if !item.read { Button("Mark as read") { respond(.read) } }
                if let now = model.clock?.now, let expiry = InsightClock.date(item.expiresAt),
                   expiry.timeIntervalSince(now) > 120 {
                    DisclosureGroup("Snooze") {
                        DatePicker("Until", selection: $snooze, in: now...expiry.addingTimeInterval(-1))
                        Button("Snooze until \(snooze.formatted(date: .abbreviated, time: .shortened))") {
                            respond(.snooze, until: snooze)
                        }
                        .disabled(snooze <= now || snooze >= expiry)
                    }
                    .onAppear { snooze = min(now.addingTimeInterval(3600), expiry.addingTimeInterval(-60)) }
                }
                Button("Mark resolved") { respond(.resolve) }
                Button("Dismiss") { respond(.dismiss) }
            }
            .disabled(model.busy)
            Section("Feedback") {
                Button("Inaccurate") { respond(.inaccurate) }
                Button("Wrong time") { respond(.wrongTiming) }
                Button("Show fewer like this") { respond(.fewer) }
                Button("Mute this category", role: .destructive) { muting = true }
                    .confirmationDialog("Mute \(item.kindLabel) insights here?", isPresented: $muting, titleVisibility: .visible) {
                        Button("Mute", role: .destructive) { respond(.mute) }
                    }
            }
            .disabled(model.busy)
        } else if ["dismissed", "snoozed", "resolved"].contains(item.state) {
            Button("Undo and return to inbox") { respond(.undo) }.disabled(model.busy)
        }
    }

    private func respond(_ action: InsightFeedback, until: Date? = nil) {
        Task {
            if await model.respond(action, until: until) { session.invalidateInsights() }
        }
    }
}

private struct InsightReminderOptions: View {
    let item: Insight
    let clock: InsightClock
    let zone: TimeZone
    let preview: (InsightReminderTiming, Date?) -> Void
    @State private var selected: InsightReminderTiming?
    @State private var custom = Date()

    private var deadline: Date? { item.confirmedDueAt.flatMap(InsightClock.date) }

    var body: some View {
        DisclosureGroup("Request a reminder") {
            if item.confirmedDueAt != nil && deadline == nil {
                Text("The deadline couldn’t be verified. Reload this insight.")
            } else {
                TimelineView(.periodic(from: .now, by: 15)) { _ in
                    let now = clock.now
                    let last = min(deadline ?? .distantFuture, now.addingTimeInterval(365 * 86400))
                    VStack(alignment: .leading, spacing: 8) {
                        Text(deadline.map { "Due \(InsightClock.zoned($0, in: zone))" }
                             ?? "No confirmed deadline · \(zone.identifier)")
                            .font(.subheadline.weight(.medium))
                        ForEach(InsightReminderTiming.allCases.filter { !$0.requiresDeadline || deadline != nil },
                                id: \.self) { timing in
                            let date = timing.reminderDate(now: now, due: deadline, timeZone: zone, custom: custom)
                            Button {
                                selected = timing
                            } label: {
                                HStack {
                                    Image(systemName: selected == timing ? "checkmark.circle.fill" : "circle")
                                    Text(label(timing))
                                    Spacer()
                                }
                                .frame(minHeight: 40)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityAddTraits(selected == timing ? .isSelected : [])
                            .accessibilityIdentifier("insights.reminder." + timing.rawValue)
                            .disabled(timing == .custom ? last <= now : date == nil)
                        }
                        if selected == .custom, last > now {
                            DatePicker("Remind me", selection: $custom, in: now...last)
                                .environment(\.timeZone, zone)
                        }
                        if let date = selected?.reminderDate(now: now, due: deadline, timeZone: zone, custom: custom) {
                            Text(InsightClock.zoned(date, in: zone))
                                .font(.subheadline.weight(.medium))
                        } else {
                            Text("Choose a future time within one year and no later than any confirmed deadline.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Button("Review reminder") {
                            if let selected { preview(selected, selected == .custom ? custom : nil) }
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("insights.reminder.preview")
                        .disabled(selected?.reminderDate(now: now, due: deadline, timeZone: zone, custom: custom) == nil)
                        Text("Reviewing won’t create a chat. Confirming starts a new regular chat for approval.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 5)
                }
            }
        }
        .onAppear {
            let hour = clock.now.addingTimeInterval(3600)
            custom = min(deadline ?? hour, hour)
        }
    }

    private func label(_ timing: InsightReminderTiming) -> String {
        switch timing {
        case .deadline: "At the deadline"
        case .before15Minutes: "15 minutes before"
        case .beforeOneHour: "1 hour before"
        case .morning: "9 AM on the due date"
        case .inOneHour: "In 1 hour"
        case .custom: "Choose a date and time"
        }
    }
}

private struct InsightDiscussionEditor: View {
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject private var settings: SettingsManager
    @ObservedObject var model: InsightDetailModel
    let review: InsightDiscussion
    let sent: (CreateRunResponse) -> Void
    @State private var message: String
    @State private var confirmed = false
    @FocusState private var editing: Bool
    @ScaledMetric(relativeTo: .body) private var messageHeight: CGFloat = 176
    @State private var submission: Task<Void, Never>?

    init(review: InsightDiscussion, model: InsightDetailModel, sent: @escaping (CreateRunResponse) -> Void) {
        self.review = review
        self.model = model
        self.sent = sent
        _message = State(initialValue: review.text)
    }

    var body: some View {
        NavigationStack {
            Form {
                if phase == .active && model.isCurrent && model.discussion?.id == review.id {
                    Section {
                        Label(review.destination, systemImage: "person.crop.circle").font(.headline)
                        GaiaDetailLabel(title: "Model", value: review.model)
                    } footer: {
                        Text("Send shares the message below with this model in a new regular chat. Your existing chats and drafts stay unchanged.")
                    }
                    Section("Review your message") {
                        TextEditor(text: $message)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: min(messageHeight, 260))
                            .focused($editing)
                            .accessibilityLabel("Message to GAIA")
                            .accessibilityIdentifier("insights.discussion.message")
                    }
                    Section {
                        Toggle("Use a new regular chat", isOn: $confirmed)
                            .accessibilityIdentifier("insights.discussion.consent")
                    } footer: {
                        Text("This chat can use memory, even if you normally start Fresh. Cancel to leave without creating a chat.")
                    }
                }
            }
            .gaiaReadableListContent()
            .scrollDismissesKeyboard(.interactively)
            .disabled(submission != nil)
            .navigationTitle("Discuss with GAIA")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { editing = false }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.discussion = nil }.disabled(submission != nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(submission == nil ? "Send" : "Sending…") {
                        guard submission == nil, confirmed, phase == .active else { return }
                        editing = false
                        submission = Task {
                            let result = await model.submitDiscussion(review, message: message, confirmed: confirmed,
                                                                      streaming: settings.providerStreamingEnabled)
                            if let result { sent(result) }
                            submission = nil
                        }
                    }
                    .accessibilityIdentifier("insights.discussion.send")
                    .accessibilityHint("Send this message in a new regular chat")
                    .disabled(!confirmed || model.busy || !model.isCurrent || phase != .active ||
                              submission != nil || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .privacySensitive()
        .interactiveDismissDisabled(submission != nil)
        .onDisappear { submission?.cancel() }
    }
}
