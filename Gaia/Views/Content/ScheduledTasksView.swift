import GaiaSDK
import SwiftUI

struct ScheduledTasksView: View {
    private struct Editor: Identifiable {
        let id = UUID()
        let task: ScheduledTask?
    }

    private struct Confirmation: Identifiable {
        let task: ScheduledTask
        let operation: ScheduledTaskOperation
        var id: String { task.id }
    }

    @StateObject private var model: ScheduledTasksViewModel
    @EnvironmentObject private var appRouter: AppRouter
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var filter = "Upcoming"
    @State private var search = ""
    @State private var editor: Editor?
    @State private var selected: ScheduledTask?
    @State private var confirmation: Confirmation?

    @State private var pendingTaskID: String?

    init(services: ServiceBundle, taskID: String? = nil) {
        _pendingTaskID = State(initialValue: taskID)
        _model = StateObject(wrappedValue: ScheduledTasksViewModel(
            service: services.scheduledTasksService, conversations: services.conversationService))
    }

    var body: some View {
        List {
            Section {
                if dynamicTypeSize.isAccessibilitySize {
                    filterPicker.pickerStyle(.menu)
                } else {
                    filterPicker.pickerStyle(.segmented)
                }
            }
            if let error = model.error {
                Text(error).foregroundStyle(.red)
            }
            if let error = model.loadError {
                VStack(alignment: .leading, spacing: 8) {
                    Text(error)
                    Button("Try again") { Task { await model.refresh() } }
                }
            }
            if model.loading {
                ProgressView("Loading tasks")
            } else if visible.isEmpty && model.loadError == nil {
                ContentUnavailableView(
                    emptyTitle, systemImage: "calendar.badge.clock",
                    description: Text(emptyDescription))
            }
            ForEach(visible) { task in
                taskRow(task)
            }
        }
        .listStyle(.insetGrouped)
        .gaiaReadableListContent()
        .navigationTitle("Tasks")
        .gaiaLibraryTitleDisplayMode()
        .searchable(text: $search, prompt: "Search tasks")
        .refreshable { await model.refresh() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.error = nil
                    editor = Editor(task: nil)
                } label: {
                    Label("New task", systemImage: "plus")
                }
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await model.refresh()
                if !Task.isCancelled, let pendingTaskID, model.loadError == nil {
                    selected = model.tasks.first { $0.id == pendingTaskID }
                    if selected == nil { model.error = "This task is no longer available." }
                    self.pendingTaskID = nil
                }
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
        }
        .sheet(item: $editor, onDismiss: { model.error = nil }) { context in
            ScheduledTaskEditor(task: context.task, model: model)
        }
        .sheet(item: $selected) { task in
            ScheduledTaskDetails(initialTask: task, model: model) { id, runId in
                selected = nil
                appRouter.openConversation(.init(id: id, runId: runId, approvalRequestId: nil))
            }
        }
        .confirmationDialog(
            confirmation?.operation == .delete ? "Delete this task?" : "Cancel this task?",
            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
            titleVisibility: .visible
        ) {
            if let pending = confirmation {
                Button(pending.operation == .delete ? "Delete task" : "Cancel task", role: .destructive) {
                    confirmation = nil
                    Task { await model.operate(pending.task, action: pending.operation) }
                }
            }
        } message: {
            if confirmation?.task.executionMode == "run" {
                Text("Future runs stop. Existing messages stay. You can stop a run already in progress in its conversation.")
            } else {
                Text("Future reminders stop. Messages already delivered stay in their conversations.")
            }
        }
    }

    private var emptyTitle: String {
        if !search.isEmpty { return "No matching tasks" }
        switch filter {
        case "Upcoming": return "No upcoming tasks"
        case "Paused": return "No paused tasks"
        case "History": return "No task history yet"
        default: return "No scheduled tasks"
        }
    }

    private var emptyDescription: String {
        if !search.isEmpty { return "Try another search or filter." }
        switch filter {
        case "History": return "Completed, failed and cancelled tasks appear here."
        case "Paused": return "Tasks you pause appear here."
        default: return "Use the plus button to schedule a reminder or AI task."
        }
    }

    private var filterPicker: some View {
        Picker("Filter tasks", selection: $filter) {
            ForEach(["Upcoming", "Paused", "History", "All"], id: \.self) { Text($0).tag($0) }
        }
    }

    private var visible: [ScheduledTask] {
        let tasks = filter == "Upcoming" ? model.upcoming : model.tasks
        return tasks.filter { task in
            let matches: Bool
            switch filter {
            case "Paused": matches = task.status == "paused"
            case "History": matches = ["completed", "failed", "cancelled"].contains(task.status)
            default: matches = true
            }
            return matches && (search.isEmpty || task.text.localizedCaseInsensitiveContains(search))
        }
    }

    private func taskRow(_ task: ScheduledTask) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(
                    task.executionMode == "run" ? "AI task" : "Reminder",
                    systemImage: task.executionMode == "run" ? "sparkles" : "bell")
                Spacer()
                Text(task.status.capitalized).foregroundStyle(.secondary)
                Menu {
                    if task.editable {
                        Button("Edit") {
                            model.error = nil
                            editor = Editor(task: task)
                        }
                    }
                    if task.status == "active" {
                        Button("Pause") { Task { await model.operate(task, action: .pause) } }
                    }
                    if task.status == "paused" {
                        Button("Resume") { Task { await model.operate(task, action: .resume) } }
                    }
                    if task.editable {
                        Button("Cancel task", role: .destructive) {
                            confirmation = Confirmation(task: task, operation: .cancel)
                        }
                    }
                    Button("Delete", role: .destructive) { confirmation = Confirmation(task: task, operation: .delete) }
                } label: {
                    Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Actions for \(task.text)")
                .disabled(model.busy)
            }
            .font(.subheadline)
            Button {
                selected = task
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(task.text).font(.headline).lineLimit(3)
                        Text(task.schedule.displayFrequency)
                            .font(.caption).foregroundStyle(.secondary)
                        if task.status == "active" {
                            Text("Next: \(ScheduledTaskFormatting.time(task.nextTriggerAt, timezone: task.schedule.timezone)) · \(task.schedule.timezone)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("scheduledTask." + task.id)
            .accessibilityHint("Shows task details and execution history")
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6)
    }
}

private struct ScheduledTaskDetails: View {
    let initialTask: ScheduledTask
    @ObservedObject var model: ScheduledTasksViewModel
    let openConversation: (String, String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var executions: [ScheduledTaskExecution]?
    @State private var historyError: String?

    var body: some View {
        let task = model.tasks.first { $0.id == initialTask.id }
        NavigationStack {
            List {
                if let task {
                    Section {
                        Text(task.text).font(.headline)
                        LabeledContent("Schedule status", value: task.status.capitalized)
                        LabeledContent("Frequency", value: task.schedule.displayFrequency)
                        if task.status == "active" {
                            LabeledContent("Next delivery", value: ScheduledTaskFormatting.time(
                                task.nextTriggerAt, timezone: task.schedule.timezone))
                        }
                        if task.status != "active", let dueAt = task.schedule.dueAt {
                            LabeledContent("Scheduled for", value: ScheduledTaskFormatting.time(dueAt, timezone: task.schedule.timezone))
                        }
                        LabeledContent("Time zone", value: task.schedule.timezone)
                        if let error = task.lastErrorMessage { Text(error).foregroundStyle(.red) }
                        if let id = task.conversationId {
                            Button("Open conversation") { openConversation(id, executions?.first?.pendingRunId) }
                        }
                    }
                    Section("Execution history") {
                        if let historyError {
                            Text(historyError).foregroundStyle(.secondary)
                        } else if executions == nil {
                            ProgressView("Loading history")
                        } else if executions?.isEmpty == true {
                            Text("No executions yet.").foregroundStyle(.secondary)
                        }
                        ForEach(executions ?? []) { execution in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(execution.status == "awaiting_run" ? "Waiting for AI run" : execution.status.replacingOccurrences(of: "_", with: " ").capitalized)
                                Text(ScheduledTaskFormatting.time(execution.startedAt, timezone: task.schedule.timezone))
                                    .font(.caption).foregroundStyle(.secondary)
                                if let error = execution.errorMessage ?? execution.skipReason {
                                    Text(error).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    if task.executionMode == "run" {
                        Text("Open the conversation to review approvals or stop a running AI task.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    ContentUnavailableView("Task no longer available", systemImage: "calendar")
                }
            }
            .navigationTitle("Task details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    do {
                        let result = try await model.history(id: initialTask.id)
                        try Task.checkCancellation()
                        executions = result
                        historyError = nil
                    } catch {
                        guard !Task.isCancelled else { return }
                        historyError = "Couldn’t refresh execution history."
                    }
                    try? await Task.sleep(for: .seconds(15))
                }
            }
        }
    }
}
