import GaiaSDK
import SwiftUI

struct ScheduledTaskEditor: View {
    private enum Choice: Hashable { case timeZone, conversation }
    @State private var choices: [Choice] = []
    let task: ScheduledTask?
    @ObservedObject var model: ScheduledTasksViewModel
    @State private var draft: ScheduledTaskDraft
    @Environment(\.dismiss) private var dismiss

    init(task: ScheduledTask?, model: ScheduledTasksViewModel) {
        self.task = task
        self.model = model
        _draft = State(initialValue: ScheduledTaskDraft(task: task))
    }

    var body: some View {
        NavigationStack(path: $choices) {
            Form {
                if let error = model.error { Section { Text(error).foregroundStyle(.red) } }
                Section {
                    Picker("Task type", selection: $draft.ai) {
                        Text("Reminder").tag(false)
                        Text("AI task").tag(true)
                    }
                    .disabled(task != nil)
                    if task?.supportsTextEditing == false {
                        if !draft.text.isEmpty { Text(draft.text) }
                        Text("This task includes content that can’t be edited here. You can still change its schedule.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        TextField(draft.ai ? "Instructions" : "Reminder message", text: $draft.text, axis: .vertical)
                            .lineLimit(3...8)
                            .accessibilityIdentifier("task.editor.message")
                    }
                } footer: {
                    Text(
                        draft.ai
                            ? "GAIA runs these instructions later. Normal AI usage and approvals apply."
                            : "Deliver your message without AI generation.")
                }
                schedule
                destination
                if draft.ai {
                    Section("AI settings") {
                        LabeledContent("Model", value: draft.model.isEmpty ? "Default" : draft.model)
                        if task != nil {
                            Text("This task keeps its original AI settings.").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationDestination(for: Choice.self) { destination in
                switch destination {
                case .timeZone:
                    TaskTimeZonePicker(selection: draft.timezone) { zone in
                        draft.timezone = zone
                        choices.removeAll()
                    }
                case .conversation:
                    TaskConversationPicker(model: model, selection: draft.conversationId) { id in
                        draft.conversationId = id
                        choices.removeAll()
                    }
                }
            }
            .disabled(model.busy)
            .navigationTitle(task == nil ? "New task" : "Edit task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(model.busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.busy ? "Saving…" : "Save") {
                        Task { if await model.save(original: task, draft: draft) { dismiss() } }
                    }
                    .disabled(model.busy || !hasRequiredFields)
                }
            }
            .interactiveDismissDisabled(model.busy)
        }
    }

    private var hasRequiredFields: Bool {
        if task == nil && draft.existingConversation && draft.conversationId.isEmpty { return false }
        if draft.repeatRule == .custom && draft.cron.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        return draft.text == task?.text || !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var schedule: some View {
        Section {
            Picker("Schedule", selection: $draft.repeatRule) {
                ForEach(ScheduledTaskRepeat.allCases) { Text($0.rawValue).tag($0) }
            }
            if draft.repeatRule == .custom {
                TextField("Cron expression", text: $draft.cron)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Text("Seconds, minutes, hours, day, month, weekday. Example: 0 0 9 * * 1-5.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                DatePicker(
                    "Date and time", selection: $draft.date,
                    displayedComponents: draft.repeatRule == .daily || draft.repeatRule == .weekdays
                        ? [.hourAndMinute] : [.date, .hourAndMinute]
                )
                .environment(\.timeZone, TimeZone(identifier: draft.timezone) ?? .current)
                if draft.repeatRule == .weekly { Text("Repeats on the selected weekday.").font(.footnote) }
            }
            NavigationLink(value: Choice.timeZone) {
                LabeledContent("Time zone", value: draft.timezone.replacingOccurrences(of: "_", with: " "))
            }
        } header: {
            Text("When")
        } footer: {
            Text("Times use this timezone, including daylight-saving changes.")
        }
    }

    private var conversationTitle: String {
        if draft.conversationId.isEmpty { return "Choose a conversation" }
        return model.conversations?.first { $0.id == draft.conversationId }?.title ?? "Original conversation"
    }

    private var destination: some View {
        Section {
            Picker("Deliver results to", selection: $draft.existingConversation) {
                Text("New task conversation").tag(false)
                Text("Existing conversation").tag(true)
            }
            .disabled(task != nil)
            if draft.existingConversation {
                if task != nil {
                    LabeledContent("Conversation", value: conversationTitle)
                        .task { await model.loadConversations() }
                } else {
                    NavigationLink(value: Choice.conversation) {
                        LabeledContent("Conversation", value: conversationTitle)
                    }
                }
            }
        } header: {
            Text("Results")
        } footer: {
            let destinationNote: LocalizedStringKey = if task != nil {
                "This task keeps its original destination."
            } else if draft.existingConversation {
                "Results appear in the conversation you choose."
            } else {
                "GAIA creates the conversation when the task first runs."
            }
            Text(
                destinationNote)
        }
    }
}

private struct TaskConversationPicker: View {
    @ObservedObject var model: ScheduledTasksViewModel
    let selection: String
    let choose: (String) -> Void
    @State private var search = ""

    var body: some View {
        List {
            if let error = model.conversationError {
                Text(error).foregroundStyle(.secondary)
                Button("Try again") { Task { await model.loadConversations() } }
            }
            if let conversations = model.conversations {
                let matches = conversations.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
                if matches.isEmpty {
                    if search.isEmpty {
                        Text("No conversations yet.").foregroundStyle(.secondary)
                    } else {
                        ContentUnavailableView.search(text: search)
                    }
                }
                ForEach(matches) { chat in
                    Button {
                        choose(chat.id)
                    } label: {
                        HStack {
                            Text(chat.title)
                            Spacer()
                            if chat.id == selection { Image(systemName: "checkmark") }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chat.id == selection ? .isSelected : [])
                }
            } else if model.conversationError == nil {
                ProgressView("Loading conversations")
            }
        }
        .navigationTitle("Conversation")
        .searchable(text: $search, prompt: "Search conversations")
        .task { await model.loadConversations() }
    }
}

private struct TaskTimeZonePicker: View {
    let selection: String
    let choose: (String) -> Void
    @State private var search = ""

    var body: some View {
        List(zones, id: \.self) { zone in
            Button {
                choose(zone)
            } label: {
                HStack {
                    Text(zone.replacingOccurrences(of: "_", with: " "))
                    Spacer()
                    if zone == selection { Image(systemName: "checkmark") }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(zone == selection ? .isSelected : [])
        }
        .navigationTitle("Time zone")
        .searchable(text: $search, prompt: "Search time zones")
    }

    private var zones: [String] {
        let zones = Set(TimeZone.knownTimeZoneIdentifiers + ["UTC", selection])
        let query = search.replacingOccurrences(of: "_", with: " ")
        return zones.filter {
            search.isEmpty || $0.replacingOccurrences(of: "_", with: " ").localizedCaseInsensitiveContains(query)
        }.sorted()
    }
}
