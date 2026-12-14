import GaiaSDK
import SwiftUI

struct InsightDetailView: View {
    @EnvironmentObject private var session: AppSessionStore
    @EnvironmentObject private var settings: SettingsManager
    @Environment(\.scenePhase) private var phase
    @StateObject private var model: InsightDetailModel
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

    var body: some View {
        List {
            if phase == .active, model.isCurrent {
                if let error = model.error {
                    Section {
                        Text(error)
                        Button("Reload") { Task { await model.load() } }
                    }
                }
                if let item = model.item {
                    explanation(item)
                    evidence(item)
                    history(item)
                    controls(item)
                    activity(item)
                }
                if let receipt = model.receipt {
                    Section("Result · \(receipt.status.capitalized)") {
                        Text(receipt.summary).textSelection(.enabled)
                        if let chat = receipt.conversationId { resultLink(chat) }
                    }
                }
                if model.busy { ProgressView("Verifying…") }
            }
        }
        .gaiaReadableListContent()
        .privacySensitive()
        .task(id: phase) {
            guard phase == .active else { model.invalidate(); return }
            await model.load()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                if !model.busy { await model.load() }
            }
        }
        .onChange(of: session.insightsRefreshID) {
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
        .onChange(of: session.insightPolicyRefreshID) {
            // Withdraw private content immediately, including a review sheet already on screen.
            model.invalidate()
        }
        .refreshable { if !model.busy { await model.load() } }
        .navigationDestination(item: $submittedChat) { chat in
            ProjectChatDestination(services: services, chatID: chat.id, authority: model.authority,
                                   pendingRunID: chat.runId)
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
            NavigationStack {
                List {
                    Section {
                        Text(preview.title).font(.headline)
                        Text(preview.description)
                        Text("Expires \(InsightClock.display(preview.expiresAt))").font(.footnote)
                    }
                    Section {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Button("Confirm action") {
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

    @ViewBuilder private func explanation(_ item: Insight) -> some View {
        Section(item.kindLabel) {
            if item.urgent { Label("Time-sensitive", systemImage: "clock.badge.exclamationmark") }
            Text(item.title).font(.title3.bold()).accessibilityIdentifier("insights.detail.title")
            Text(item.summary)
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
            LabeledContent("Confidence", value: item.confidence)
            LabeledContent("Status", value: item.state.capitalized)
            if let until = item.snoozedUntil {
                LabeledContent("Snoozed until", value: InsightClock.display(until))
            }
        }
        Section("Why now?") {
            Text(item.why)
            LabeledContent("Last verified", value: InsightClock.display(item.verifiedAt))
            LabeledContent("Expires", value: InsightClock.display(item.expiresAt))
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
            Section("Activity") {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, entry in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(actionLabel(entry.action)).font(.headline)
                        Text("\(entry.status.capitalized) · \(InsightClock.display(entry.at))")
                            .font(.footnote).foregroundStyle(.secondary)
                        if let chat = entry.conversationId { resultLink(chat) }
                    }
                }
            }
        }
    }

    private func resultLink(_ id: String) -> some View {
        NavigationLink("Open chat") {
            ProjectChatDestination(services: services, chatID: id, authority: model.authority)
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
                        Button(actionLabel(action) + "…") {
                            Task { await model.review(action) }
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

private struct InsightDiscussionEditor: View {
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject private var settings: SettingsManager
    @ObservedObject var model: InsightDetailModel
    let review: InsightDiscussion
    let sent: (CreateRunResponse) -> Void
    @State private var message: String
    @State private var confirmed = false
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
                        LabeledContent("Model", value: review.model)
                    } footer: {
                        Text("Send shares the message below with this model in a new regular chat. Your existing chats and drafts stay unchanged.")
                    }
                    Section("Review your message") {
                        TextEditor(text: $message)
                            .frame(minHeight: 176)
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
            .disabled(submission != nil)
            .navigationTitle("Discuss with GAIA")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.discussion = nil }.disabled(submission != nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(submission == nil ? "Send" : "Sending…") {
                        guard submission == nil, confirmed, phase == .active else { return }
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
