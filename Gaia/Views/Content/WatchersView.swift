import GaiaSDK
import SwiftUI

private func watcherTime(_ timestamp: String) -> String {
    ScheduledTaskFormatting.date(timestamp)?.formatted(date: .abbreviated, time: .shortened) ?? timestamp
}

struct WatchersView: View {
    private struct Editor: Identifiable {
        let id = UUID()
        let original: Watcher?
    }

    let service: WatchersService
    let tools: ToolService
    let devices: ConnectedDeviceService
    var initialID: String? = nil
    @State private var openedInitial = false
    @State private var items: [Watcher] = []
    @State private var search = ""
    @State private var editor: Editor?
    @State private var detail: Watcher?
    @State private var pendingEditor: Watcher?
    @State private var pendingDeletion: Watcher?
    @State private var deletion: Watcher?
    @State private var error: String?
    @State private var loading = true
    @State private var busy = false
    @State private var generation = 0
    @State private var authority = OAuthCredentialState.shared.snapshot().authority

    private var visible: [Watcher] {
        items.filter { search.isEmpty || [$0.title, $0.instruction, $0.source].contains(where: { $0.localizedCaseInsensitiveContains(search) }) }
    }

    var body: some View {
        List {
            if let error {
                Section {
                    Text(error).foregroundStyle(.red)
                    Button("Try again") { Task { await refresh() } }
                }
            }
            if loading {
                ProgressView("Loading watchers")
            } else if visible.isEmpty && error == nil {
                ContentUnavailableView(search.isEmpty ? "No watchers yet" : "No matching watchers", systemImage: "eye")
            }
            ForEach(visible) { watcher in
                Button { detail = watcher } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(watcher.title).font(.headline)
                        Text(watcher.source).foregroundStyle(.secondary)
                        Text(watcher.status.replacingOccurrences(of: "_", with: " ").capitalized)
                            .font(.caption).foregroundStyle(.tint)
                        if let next = watcher.nextCheckAt {
                            Text("Next check \(watcherTime(next))").font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 4)
                }.buttonStyle(.plain)
            }
        }
        .navigationTitle("Watchers")
        .searchable(text: $search, prompt: "Search watchers")
        .refreshable { await refresh() }
        .task { await refresh() }
        .toolbar {
            Button { editor = Editor(original: nil) } label: { Label("New watcher", systemImage: "plus") }
                .disabled(busy)
        }
        .sheet(item: $editor) { target in
            WatcherEditorView(original: target.original, tools: tools, devices: devices) { body in
                guard current else { throw CancellationError() }
                try await service.save(id: target.original?.id, body: body)
                await refresh()
            }
        }
        .sheet(item: $detail, onDismiss: {
            if let pendingEditor {
                editor = Editor(original: pendingEditor)
                self.pendingEditor = nil
            }
            if let pendingDeletion {
                deletion = pendingDeletion
                self.pendingDeletion = nil
            }
        }) { watcher in
            WatcherDetailView(watcher: watcher, service: service, edit: {
                pendingEditor = watcher
                detail = nil
            }, operate: { action in
                if action == .delete { pendingDeletion = watcher }
                detail = nil
                if action != .delete { await operate(watcher, action) }
            })
        }
        .alert("Delete watcher?", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }), presenting: deletion) { watcher in
            Button("Delete", role: .destructive) { Task { await operate(watcher, .delete) } }
            Button("Keep watcher", role: .cancel) {}
        } message: { watcher in Text("Delete \(watcher.title) and its check history?") }
    }

    private var current: Bool { authority == OAuthCredentialState.shared.snapshot().authority && !Task.isCancelled }

    @MainActor private func refresh() async {
        guard current else { return }
        generation += 1
        let request = generation
        do {
            let result = try await service.list()
            guard current, request == generation else { return }
            items = result
            if !openedInitial, let initialID, let watcher = result.first(where: { $0.id == initialID }) {
                openedInitial = true
                detail = watcher
            }
            error = nil
        } catch {
            guard current, request == generation else { return }
            self.error = "Couldn’t load watchers. Pull to refresh and try again."
        }
        loading = false
    }

    @MainActor private func operate(_ watcher: Watcher, _ operation: WatchersService.Operation) async {
        guard !busy, current else { return }
        busy = true
        defer { busy = false }
        do {
            try await service.operate(id: watcher.id, operation: operation)
            await refresh()
        } catch {
            guard current else { return }
            self.error = "Couldn’t confirm the change. Refresh before trying again."
        }
    }
}

private struct WatcherDetailView: View {
    let watcher: Watcher
    let service: WatchersService
    @EnvironmentObject private var router: AppRouter
    let edit: () -> Void
    let operate: (WatchersService.Operation) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var checks: [WatcherCheck] = []
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(watcher.instruction)
                    LabeledContent("Source", value: watcher.source)
                    LabeledContent("Status", value: watcher.status.replacingOccurrences(of: "_", with: " ").capitalized)
                    if let next = watcher.nextCheckAt { LabeledContent("Next check", value: watcherTime(next)) }
                    if let lastError = watcher.lastError { Text(lastError).foregroundStyle(.red) }
                }
                Section("Check history") {
                    if loading { ProgressView() }
                    else if let error { Text(error); Button("Try again") { Task { await load() } } }
                    else if checks.isEmpty { Text("No checks recorded yet.").foregroundStyle(.secondary) }
                    ForEach(checks) { check in
                        VStack(alignment: .leading, spacing: 5) {
                            Text((check.decision ?? check.status).replacingOccurrences(of: "_", with: " ").capitalized).font(.headline)
                            Text(watcherTime(check.scheduledAt)).font(.caption).foregroundStyle(.secondary)
                            if let summary = check.summary { Text(summary) }
                            if let delivery = check.deliveryStatus { Text("Delivery · \(delivery)") }
                            if let start = check.gapStartedAt, let end = check.gapEndedAt {
                                Text("Observation gap from \(watcherTime(start)) to \(watcherTime(end))").font(.caption)
                            }
                        }
                    }
                }
                Section {
                    if watcher.observe["kind"]?.stringValue == "device_rule" {
                        Button("Open device rules") {
                            dismiss()
                            router.requestConnectedDevices()
                        }
                    } else {
                        Button("Edit watcher", action: edit)
                    }
                    if watcher.status != "completed" {
                        Button(watcher.status == "active" ? "Pause" : "Resume") {
                            Task { await operate(watcher.status == "active" ? .pause : .resume) }
                        }
                    }
                    Button("Delete watcher", role: .destructive) { Task { await operate(.delete) } }
                }
            }
            .navigationTitle(watcher.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Close") { dismiss() } }
            .refreshable { await load() }
            .task { await load() }
        }
    }

    @MainActor private func load() async {
        do {
            let result = try await service.history(id: watcher.id)
            try Task.checkCancellation()
            checks = result
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            self.error = "Couldn’t load check history."
        }
        loading = false
    }
}

private struct MatchSettings {
    var behavior: String
    var baseline: Bool
    var run: Bool
    var conversation: String
    var lookups: String
    var actions: String
    var cooldown: String
    var cron: String
    var zone: String
    var comparison: String
    var model: String

    init(_ original: Watcher?) {
        behavior = original?.matchBehavior ?? "condition"
        baseline = original?.firstCheck == "baseline"
        run = original?.onMatch == "run"
        conversation = original?.conversationId ?? ""
        lookups = original?.lookupTools?.joined(separator: ", ") ?? ""
        actions = original?.actionTools?.joined(separator: ", ") ?? ""
        cooldown = String(original?.cooldownSeconds ?? 0)
        cron = original?.schedule?["recurrenceRule"]?.stringValue ?? ""
        zone = original?.schedule?["timezone"]?.stringValue ?? TimeZone.current.identifier
        model = original?.model ?? ""
        if let value = original?.comparison, let data = try? JSONEncoder().encode(value) {
            comparison = String(decoding: data, as: UTF8.self)
        } else { comparison = "" }
    }

    func apply(to patch: inout [String: JSONValue], original: Watcher?) throws {
        if behavior != (original?.matchBehavior ?? "condition") { patch["matchBehavior"] = .string(behavior) }
        let first = baseline ? "baseline" : "evaluate"
        if first != (original?.firstCheck ?? "evaluate") || patch["matchBehavior"] != nil { patch["firstCheck"] = .string(first) }
        if run != (original?.onMatch == "run") { patch["onMatch"] = .string(run ? "run" : "notify") }
        if original == nil, !conversation.isEmpty { patch["conversationId"] = .string(conversation) }
        if !model.isEmpty, model != original?.model { patch["model"] = .string(model) }
        guard let seconds = Int(cooldown), seconds >= 0 else { throw ScheduledTaskFailure.validation("Enter a non-negative cooldown in seconds.") }
        if seconds != (original?.cooldownSeconds ?? 0) { patch["cooldownSeconds"] = .number(Double(seconds)) }
        for (key, value, previous) in [("lookupTools", lookups, original?.lookupTools), ("actionTools", run ? actions : "", original?.actionTools)] {
            let list = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if list != (previous ?? []) { patch[key] = .array(list.map(JSONValue.string)) }
        }
        if comparison.isEmpty {
            if original?.comparison != nil { patch["comparison"] = .null }
        } else {
            guard let value = try? JSONDecoder().decode([String: JSONValue].self, from: Data(comparison.utf8)) else {
                throw ScheduledTaskFailure.validation("Enter a comparison object.")
            }
            if original?.comparison != value { patch["comparison"] = .object(value) }
        }
    }
}

private struct WatcherEditorView: View {
    let tools: ToolService
    let devices: ConnectedDeviceService
    let original: Watcher?
    let save: ([String: JSONValue]) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var instruction: String
    @State private var event: Bool
    @State private var source: String
    @State private var device: String
    @State private var stream: String
    @State private var arguments: String
    @State private var requiredKeys: [String] = []
    @State private var interval: String
    @State private var settings: MatchSettings
    @State private var ongoing: Bool
    @State private var busy = false
    @State private var error: String?

    init(original: Watcher?, tools: ToolService, devices: ConnectedDeviceService, save: @escaping ([String: JSONValue]) async throws -> Void) {
        self.original = original
        self.save = save
        self.tools = tools
        self.devices = devices
        let observation = original?.observe ?? [:]
        _name = State(initialValue: original?.name ?? "")
        _instruction = State(initialValue: original?.instruction ?? "")
        _event = State(initialValue: observation["kind"]?.stringValue == "device_event")
        _source = State(initialValue: observation["function"]?.stringValue ?? observation["eventType"]?.stringValue ?? "")
        _device = State(initialValue: observation["deviceId"]?.stringValue ?? "")
        _stream = State(initialValue: observation["streamKey"]?.stringValue ?? "")
        let data = try? JSONEncoder().encode(observation["arguments"] ?? .object([:]))
        _arguments = State(initialValue: data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}")
        _settings = State(initialValue: MatchSettings(original))
        _interval = State(initialValue: Self.seconds(original))
        _ongoing = State(initialValue: original?.repeatMode != "once")
    }

    private static func seconds(_ item: Watcher?) -> String {
        if case let .number(seconds)? = item?.schedule?["intervalSeconds"] { return String(Int(seconds)) }
        return item == nil ? "300" : ""
    }

    var body: some View {
        NavigationStack {
            Form {
                if original?.status == "completed" {
                    Text("Edits keep this watcher completed.").foregroundStyle(.secondary)
                }
                Section {
                    TextField("Name", text: $name)
                    TextField("What should GAIA watch for?", text: $instruction, axis: .vertical)
                }
                Section("Observation") {
                    Picker("Source", selection: $event) { Text("Tool").tag(false); Text("Device event").tag(true) }
                        .pickerStyle(.segmented)
                        .onChange(of: event) { _, isEvent in
                            source = ""
                            stream = ""
                            arguments = "{}"
                            interval = isEvent ? "" : "300"
                        }
                }
                WatcherSourceFields(tools: tools, devices: devices, event: event, source: $source,
                                    deviceID: $device, stream: $stream, arguments: $arguments, requiredKeys: $requiredKeys)
                Section {
                    TextField("Interval in seconds", text: $interval).keyboardType(.numberPad)
                    Toggle("Keep watching after a match", isOn: $ongoing)
                } footer: {
                    if event { Text("Leave the interval empty to check each event.") }
                    else if let cron = original?.schedule?["recurrenceRule"]?.stringValue { Text("Current schedule: \(cron)") }
                }
                DisclosureGroup("Match settings") {
                    Picker("Match policy", selection: $settings.behavior) {
                        Text("Whenever it matches").tag("condition")
                        Text("When it starts matching").tag("transition")
                        Text("New matching items").tag("new_match")
                    }
                    .onChange(of: settings.behavior) { _, value in settings.baseline = value != "condition" }
                    Toggle("Use the first check as a baseline", isOn: $settings.baseline)
                    Toggle("Start a Run on match", isOn: $settings.run)
                    if settings.run || !settings.lookups.isEmpty {
                        TextField("Conversation ID", text: $settings.conversation).disabled(original != nil)
                    }
                    TextField("Lookup functions, comma-separated", text: $settings.lookups)
                    if settings.run { TextField("Action functions, comma-separated", text: $settings.actions) }
                    TextField("Cooldown in seconds", text: $settings.cooldown).keyboardType(.numberPad)
                    TextField("Calendar schedule (cron)", text: $settings.cron)
                    if !settings.cron.isEmpty { TextField("Time zone", text: $settings.zone) }
                    TextField("Exact comparison (optional JSON)", text: $settings.comparison, axis: .vertical)
                    TextField("Model (optional)", text: $settings.model)
                }.textInputAutocapitalization(.never).autocorrectionDisabled()
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(original == nil ? "New watcher" : "Edit watcher")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await submit() } }.disabled(busy) }
            }
            .interactiveDismissDisabled(busy)
        }
    }

    @MainActor private func submit() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let trim: (String) -> String = { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard !trim(instruction).isEmpty, !trim(source).isEmpty else {
                throw ScheduledTaskFailure.validation("Enter a condition and an observation source.")
            }
            var observed: [String: JSONValue] = ["kind": .string(event ? "device_event" : "tool")]
            if event {
                guard !trim(device).isEmpty else { throw ScheduledTaskFailure.validation("Enter a device ID.") }
                observed["deviceId"] = .string(trim(device))
                observed["eventType"] = .string(trim(source))
                if !trim(stream).isEmpty { observed["streamKey"] = .string(trim(stream)) }
            } else {
                observed["function"] = .string(trim(source))
                guard let args = try? JSONDecoder().decode([String: JSONValue].self, from: Data(arguments.utf8)) else {
                    throw ScheduledTaskFailure.validation("Enter a JSON object for function arguments.")
                }
                if let missing = requiredKeys.first(where: { args[$0] == nil }) {
                    throw ScheduledTaskFailure.validation("Enter a value for \(missing).")
                }
                observed["arguments"] = .object(args)
            }
            var patch: [String: JSONValue] = [:]
            var previous = original?.observe
            previous?.removeValue(forKey: "toolId")
            if previous != observed { patch["observe"] = .object(observed) }
            if original?.instruction != trim(instruction) { patch["instruction"] = .string(trim(instruction)) }
            if !trim(name).isEmpty, original?.name != trim(name) { patch["name"] = .string(trim(name)) }
            let mode = ongoing ? "ongoing" : "once"
            if original?.repeatMode != mode { patch["repeat"] = .string(mode) }
            try settings.apply(to: &patch, original: original)
            if !settings.cron.isEmpty {
                let schedule: [String: JSONValue] = ["recurrenceRule": .string(trim(settings.cron)), "timezone": .string(trim(settings.zone))]
                if schedule != original?.schedule { patch["schedule"] = .object(schedule) }
            } else if original == nil || original?.schedule?["recurrenceRule"] != nil || interval != Self.seconds(original) || previous?["kind"] != observed["kind"] {
                if let seconds = Int(interval), seconds > 0 { patch["schedule"] = .object(["intervalSeconds": .number(Double(seconds))]) }
                else if event && interval.isEmpty { if original?.schedule != nil { patch["schedule"] = .null } }
                else { throw ScheduledTaskFailure.validation("Enter a positive interval in seconds.") }
            }
            if !patch.isEmpty { try await save(patch) }
            dismiss()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
