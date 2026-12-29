import GaiaSDK
import SwiftUI

private func watcherTime(_ timestamp: String) -> String {
    ScheduledTaskFormatting.date(timestamp)?.formatted(date: .abbreviated, time: .shortened) ?? timestamp
}

private extension WatcherCheck {
    var outcomeTitle: String {
        switch decision {
        case "notify": "Match found"
        case "quiet": "Quiet check"
        case "insufficient_evidence": "Not enough information"
        default: (decision ?? status).replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    var deliveryDescription: String? {
        switch deliveryStatus {
        case nil: nil
        case "delivered": "Delivered"
        case "dispatching": "Delivery in progress"
        case let status?: "Delivery \(status.replacingOccurrences(of: "_", with: " "))"
        }
    }
}

struct WatchersView: View {
    let service: WatchersService
    let tools: ToolService
    let devices: ConnectedDeviceService
    var initialID: String? = nil
    var onCloseLinkedWatcher: (() -> Void)? = nil
    @State private var openedInitial = false
    @State private var linkedFlowPresented = false
    @State private var items: [Watcher] = []
    @State private var search = ""
    @State private var editor: WatcherEditorTarget?
    @State private var detail: Watcher?
    @State private var pendingEditor: WatcherEditorTarget?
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
                    }
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .combine)
                }.buttonStyle(.plain)
            }
        }
        .gaiaReadableListContent()
        .gaiaLibraryTitleDisplayMode()
        .navigationTitle("Watchers")
        .searchable(text: $search, prompt: "Search watchers")
        .refreshable { await refresh() }
        .task { await refresh() }
        .toolbar {
            Button { editor = .new } label: { Label("New watcher", systemImage: "plus") }
                .disabled(busy)
        }
        .sheet(item: $editor, onDismiss: finishLinkedFlow) { target in
            WatcherEditorView(target: target, tools: tools, devices: devices) { body in
                guard current else { throw CancellationError() }
                try await service.save(id: target.original?.id, body: body)
                await refresh()
            }
        }
        .sheet(item: $detail, onDismiss: {
            if let pendingEditor {
                editor = pendingEditor
                self.pendingEditor = nil
            } else if let pendingDeletion {
                deletion = pendingDeletion
                self.pendingDeletion = nil
            } else {
                finishLinkedFlow()
            }
        }) { watcher in
            WatcherDetailView(initialWatcher: watcher, service: service, didRefresh: { refreshed in
                if let index = items.firstIndex(where: { $0.id == refreshed.id }) { items[index] = refreshed }
            }, edit: { target in
                pendingEditor = target
                detail = nil
            }, operate: { latest, action in
                if action == .delete {
                    pendingDeletion = latest
                    detail = nil
                    return true
                }
                return await operate(latest, action)
            })
        }
        .alert("Delete watcher?", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }), presenting: deletion) { watcher in
            Button("Delete", role: .destructive) {
                Task { if await operate(watcher, .delete) { finishLinkedFlow() } }
            }
            Button("Keep watcher", role: .cancel) { finishLinkedFlow() }
        } message: { watcher in Text("Delete \(watcher.title) and its check history?") }
    }

    private func finishLinkedFlow() {
        if linkedFlowPresented {
            linkedFlowPresented = false
            onCloseLinkedWatcher?()
        }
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
            error = nil
            if !openedInitial, let initialID {
                let watcher: Watcher
                if let listed = result.first(where: { $0.id == initialID }) {
                    watcher = listed
                } else {
                    do {
                        watcher = try await service.get(id: initialID)
                    } catch {
                        guard current, request == generation else { return }
                        self.error = "Couldn’t open the linked watcher. It may have been deleted or you may no longer have access."
                        loading = false
                        return
                    }
                }
                guard current, request == generation else { return }
                openedInitial = true
                linkedFlowPresented = true
                detail = watcher
            }
        } catch {
            guard current, request == generation else { return }
            self.error = "Couldn’t load watchers. Pull to refresh and try again."
        }
        loading = false
    }

    @MainActor private func operate(_ watcher: Watcher, _ operation: WatchersService.Operation) async -> Bool {
        guard !busy, current else { return false }
        busy = true
        defer { busy = false }
        do {
            try await service.operate(id: watcher.id, operation: operation)
            await refresh()
            return current
        } catch {
            guard current else { return false }
            self.error = "Couldn’t confirm the change. Refresh before trying again."
            return false
        }
    }
}

private struct WatcherCheckRow: View {
    let check: WatcherCheck

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(check.outcomeTitle).font(.headline)
            Text(watcherTime(check.scheduledAt)).font(.caption).foregroundStyle(.secondary)
            if let summary = check.summary { Text(summary) }
            if let delivery = check.deliveryDescription { Text(delivery).font(.subheadline) }
            if let start = check.gapStartedAt, let end = check.gapEndedAt {
                Text("Observation gap from \(watcherTime(start)) to \(watcherTime(end))").font(.caption)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct OriginatingWatcherCheckView: View {
    let id: String
    let checkId: String
    let service: WatchersService
    @State private var result: WatcherCheck?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        List {
            Section("Originating check") {
                LabeledContent("Check ID", value: checkId)
                if let result { WatcherCheckRow(check: result) }
                else if failed {
                    Text("This check could not be loaded.")
                    Button("Try again") { attempt += 1 }
                } else { ProgressView("Loading check") }
            }
            NavigationLink("Open Watcher history", value: GaiaTabShellView.MoreRoute.watchers(id: id))
        }
        .navigationTitle("Watcher check")
        .task(id: "\(id)/\(checkId)/\(attempt)") {
            result = nil
            failed = false
            do {
                let record = try await service.check(id: id, checkId: checkId)
                try Task.checkCancellation()
                result = record
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

private struct WatcherDetailView: View {
    let initialWatcher: Watcher
    let service: WatchersService
    @EnvironmentObject private var router: AppRouter
    let didRefresh: (Watcher) -> Void
    let edit: (WatcherEditorTarget) -> Void
    let operate: (Watcher, WatchersService.Operation) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var refreshedWatcher: Watcher?
    @State private var operationInFlight = false
    @State private var refreshGeneration = 0
    private var watcher: Watcher { refreshedWatcher ?? initialWatcher }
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
                    if loading { ProgressView("Loading checks") }
                    else if let error { Text(error); Button("Try again") { Task { await load() } } }
                    else if checks.isEmpty { Text("No checks recorded yet.").foregroundStyle(.secondary) }
                    ForEach(checks) { check in
                        WatcherCheckRow(check: check)
                    }
                }
                Section {
                    if watcher.observe["kind"]?.stringValue == "device_rule" {
                        Button("Open device rules") {
                            dismiss()
                            router.requestConnectedDevices()
                        }
                    } else {
                        if watcher.status == "completed" {
                            Button("Watch again") { edit(.again(watcher)) }
                        }
                        Button("Edit watcher") { edit(.edit(watcher)) }
                    }
                    if watcher.status != "completed" {
                        Button(watcher.status == "active" ? "Pause" : "Resume") {
                            Task {
                                guard !operationInFlight else { return }
                                operationInFlight = true
                                defer { operationInFlight = false }
                                if await operate(watcher, watcher.status == "active" ? .pause : .resume) {
                                    await load()
                                } else {
                                    error = "Couldn’t confirm the watcher’s status. Refresh to try again."
                                }
                            }
                        }
                    }
                    Button("Delete watcher", role: .destructive) { Task { _ = await operate(watcher, .delete) } }
                }
                .disabled(operationInFlight)
            }
            .gaiaReadableListContent()
            .navigationTitle(watcher.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .refreshable { await load() }
            .task { await load() }
        }
    }

    @MainActor private func load() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        let authority = OAuthCredentialState.shared.snapshot().authority
        do {
            async let latest = service.get(id: initialWatcher.id)
            async let history = service.history(id: initialWatcher.id)
            let (item, entries) = try await (latest, history)
            guard !Task.isCancelled, generation == refreshGeneration,
                  authority == OAuthCredentialState.shared.snapshot().authority else { return }
            refreshedWatcher = item
            didRefresh(item)
            checks = entries
            error = nil
        } catch {
            guard !Task.isCancelled, generation == refreshGeneration,
                  authority == OAuthCredentialState.shared.snapshot().authority else { return }
            self.error = "Couldn’t refresh this watcher and its check history."
        }
        loading = false
    }
}

struct WatcherMatchSettings {
    var behavior: String
    var baseline: Bool
    var run: Bool
    var conversation: String
    var lookups: String
    var actions: String
    var cooldown: String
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
        let modelID = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if modelID.isEmpty, let previous = original?.model, !previous.isEmpty {
            throw ScheduledTaskFailure.validation("Keep the current model or enter a replacement.")
        }
        if !modelID.isEmpty, modelID != original?.model { patch["model"] = .string(modelID) }
        guard let seconds = Int(cooldown), (0...86_400).contains(seconds) else {
            throw ScheduledTaskFailure.validation("Enter a cooldown from 0 through 86,400 seconds.")
        }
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

struct WatcherScheduleDraft: Equatable {
    enum Choice: Hashable {
        case eachEvent, interval(Int), custom, calendar
    }

    static let presets = [300, 900, 3_600, 86_400]
    var choice: Choice
    var customSeconds = ""
    var cron = ""
    var timeZone = TimeZone.current.identifier

    init(schedule: [String: JSONValue]?, event: Bool) {
        if let rule = schedule?["recurrenceRule"]?.stringValue {
            choice = .calendar
            cron = rule
            timeZone = schedule?["timezone"]?.stringValue ?? timeZone
        } else if case .number(let value)? = schedule?["intervalSeconds"], let seconds = Int(exactly: value) {
            choice = Self.presets.contains(seconds) ? .interval(seconds) : .custom
            customSeconds = String(seconds)
        } else {
            choice = event ? .eachEvent : .interval(300)
        }
    }

    func value() throws -> JSONValue? {
        switch choice {
        case .eachEvent: return nil
        case .interval(let seconds): return .object(["intervalSeconds": .number(Double(seconds))])
        case .custom:
            guard let seconds = Int(customSeconds.trimmingCharacters(in: .whitespacesAndNewlines)),
                  (1...31_536_000).contains(seconds) else {
                throw ScheduledTaskFailure.validation("Enter a whole number of seconds from 1 through 31,536,000.")
            }
            return .object(["intervalSeconds": .number(Double(seconds))])
        case .calendar:
            let rule = cron.trimmingCharacters(in: .whitespacesAndNewlines)
            let zone = timeZone.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rule.isEmpty, !zone.isEmpty else {
                throw ScheduledTaskFailure.validation("Enter a cron expression and time zone.")
            }
            return .object(["recurrenceRule": .string(rule), "timezone": .string(zone)])
        }
    }
}

enum WatcherEditorTarget: Identifiable {
    case new, edit(Watcher), again(Watcher)

    var seed: Watcher? {
        switch self {
        case .new: nil
        case .edit(let watcher), .again(let watcher): watcher
        }
    }

    var original: Watcher? {
        if case .edit(let watcher) = self { watcher } else { nil }
    }

    var isWatchAgain: Bool {
        if case .again = self { true } else { false }
    }

    var title: String {
        switch self {
        case .new: "New watcher"
        case .edit: "Edit watcher"
        case .again: "Watch again"
        }
    }

    var id: String { title + (seed?.id ?? "") }
}

private struct WatcherEditorView: View {
    let tools: ToolService
    let devices: ConnectedDeviceService
    let target: WatcherEditorTarget
    private var original: Watcher? { target.original }
    let save: ([String: JSONValue]) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var instruction: String
    @State private var event: Bool
    @State private var source: String
    @State private var device: String
    @State private var stream: String
    @State private var arguments: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var functionSchema: [String: JSONValue] = [:]
    @State private var schedule: WatcherScheduleDraft
    @State private var settings: WatcherMatchSettings
    @State private var ongoing: Bool
    @State private var busy = false
    @State private var error: String?

    init(target: WatcherEditorTarget, tools: ToolService, devices: ConnectedDeviceService, save: @escaping ([String: JSONValue]) async throws -> Void) {
        self.target = target
        let seed = target.seed
        self.save = save
        self.tools = tools
        self.devices = devices
        let observation = seed?.observe ?? [:]
        _name = State(initialValue: seed?.name ?? "")
        _instruction = State(initialValue: seed?.instruction ?? "")
        _event = State(initialValue: observation["kind"]?.stringValue == "device_event")
        _source = State(initialValue: observation["function"]?.stringValue ?? observation["eventType"]?.stringValue ?? "")
        _device = State(initialValue: observation["deviceId"]?.stringValue ?? "")
        _stream = State(initialValue: observation["streamKey"]?.stringValue ?? "")
        let data = try? JSONEncoder().encode(observation["arguments"] ?? .object([:]))
        _arguments = State(initialValue: data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}")
        var initialSettings = WatcherMatchSettings(seed)
        if target.isWatchAgain { initialSettings.baseline = true }
        _settings = State(initialValue: initialSettings)
        _schedule = State(initialValue: WatcherScheduleDraft(schedule: seed?.schedule, event: observation["kind"]?.stringValue == "device_event"))
        _ongoing = State(initialValue: seed?.repeatMode != "once")
    }

    var body: some View {
        NavigationStack {
            Form {
                if target.isWatchAgain {
                    Text("The new watcher starts with a quiet baseline. The original keeps its history.").foregroundStyle(.secondary)
                } else if original?.status == "completed" {
                    Text("Edits keep this watcher completed.").foregroundStyle(.secondary)
                }
                Section {
                    WatcherLabeledInput("Name", stacked: true) {
                        TextField("Optional", text: $name)
                    }
                    WatcherLabeledInput("Condition", stacked: true) {
                        TextField("What should GAIA watch for?", text: $instruction, axis: .vertical)
                    }
                }
                Section("Observation") {
                    sourcePicker
                        .onChange(of: event) { _, isEvent in
                            source = ""
                            stream = ""
                            arguments = "{}"
                            if isEvent && schedule.choice == .interval(300) { schedule.choice = .eachEvent }
                            if !isEvent && schedule.choice == .eachEvent { schedule.choice = .interval(300) }
                        }
                }
                WatcherSourceFields(tools: tools, devices: devices, event: event, source: $source,
                                    deviceID: $device, stream: $stream, arguments: $arguments, functionSchema: $functionSchema)
                Section("Schedule") {
                    Picker("Check", selection: $schedule.choice) {
                        if event { Text("On each event").tag(WatcherScheduleDraft.Choice.eachEvent) }
                        ForEach(WatcherScheduleDraft.presets, id: \.self) { seconds in
                            Text("Every \(Duration.seconds(seconds).formatted(.units(allowed: [.days, .hours, .minutes], width: .wide)))")
                                .tag(WatcherScheduleDraft.Choice.interval(seconds))
                        }
                        Text("Custom interval").tag(WatcherScheduleDraft.Choice.custom)
                        Text("Calendar schedule").tag(WatcherScheduleDraft.Choice.calendar)
                    }
                    if schedule.choice == .custom {
                        WatcherLabeledInput("Interval in seconds") {
                            TextField("Interval in seconds", text: $schedule.customSeconds).keyboardType(.numberPad)
                        }
                    } else if schedule.choice == .calendar {
                        TextField("Cron expression", text: $schedule.cron)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        WatcherLabeledInput("Time zone") {
                            TextField("Time zone", text: $schedule.timeZone)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                        }
                    }
                    Toggle("Keep watching after a match", isOn: $ongoing)
                }
                DisclosureGroup("Match settings") {
                    Picker("Match policy", selection: $settings.behavior) {
                        Text("Whenever it matches").tag("condition")
                        Text("When it starts matching").tag("transition")
                        Text("New matching items").tag("new_match")
                    }
                    .onChange(of: settings.behavior) { _, value in settings.baseline = target.isWatchAgain || value != "condition" }
                    Toggle("Use the first check as a baseline", isOn: $settings.baseline)
                        .disabled(target.isWatchAgain)
                        .accessibilityHint("The first check records the starting value without sending an alert.")
                    Toggle("Start a Run on match", isOn: $settings.run)
                    if settings.run || !settings.lookups.isEmpty || target.seed?.conversationId?.isEmpty == false {
                        WatcherLabeledInput("Conversation ID", stacked: true) {
                            TextField("Conversation ID", text: $settings.conversation).disabled(original != nil)
                        }
                    }
                    TextField("Lookup functions, comma-separated", text: $settings.lookups)
                    if settings.run { TextField("Action functions, comma-separated", text: $settings.actions) }
                    WatcherLabeledInput("Cooldown in seconds") {
                        TextField("Cooldown in seconds", text: $settings.cooldown).keyboardType(.numberPad)
                    }
                    TextField("Exact comparison (optional JSON)", text: $settings.comparison, axis: .vertical)
                    TextField("Model (optional)", text: $settings.model)
                }.textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            .scrollDismissesKeyboard(.interactively)
            .disabled(busy)
            .alert("Couldn’t save watcher", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button(dismissing: "OK", role: .cancel)
            } message: { Text(error ?? "") }
            .navigationTitle(target.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(target.isWatchAgain ? "Create watcher" : "Save") { Task { await submit() } }.disabled(busy)
                }
            }
            .interactiveDismissDisabled(busy)
        }
    }

    @ViewBuilder private var sourcePicker: some View {
        let picker = Picker("Source", selection: $event) { Text("Tool").tag(false); Text("Device event").tag(true) }
        if dynamicTypeSize.isAccessibilitySize { picker.pickerStyle(.menu) }
        else { picker.pickerStyle(.segmented) }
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
                if let issue = WatcherArguments.validationMessage(for: args, schema: functionSchema) {
                    throw ScheduledTaskFailure.validation(issue)
                }
                observed["arguments"] = .object(args)
            }
            var patch: [String: JSONValue] = [:]
            var previous = original?.observe
            previous?.removeValue(forKey: "toolId")
            if previous != observed { patch["observe"] = .object(observed) }
            if original?.instruction != trim(instruction) { patch["instruction"] = .string(trim(instruction)) }
            if trim(name).isEmpty, let original, !original.name.isEmpty {
                throw ScheduledTaskFailure.validation("Keep the current name or enter a replacement.")
            }
            if !trim(name).isEmpty, original?.name != trim(name) { patch["name"] = .string(trim(name)) }
            let mode = ongoing ? "ongoing" : "once"
            if original?.repeatMode != mode { patch["repeat"] = .string(mode) }
            try settings.apply(to: &patch, original: original)
            let priorSchedule = WatcherScheduleDraft(schedule: original?.schedule, event: previous?["kind"]?.stringValue == "device_event")
            if original == nil || schedule != priorSchedule {
                let updated = try schedule.value()
                if let updated, updated != original?.schedule.map(JSONValue.object) { patch["schedule"] = updated }
                else if updated == nil, original?.schedule != nil { patch["schedule"] = .null }
            }
            if !patch.isEmpty { try await save(patch) }
            dismiss()
        } catch {
            guard !Task.isCancelled else { return }
            switch error {
            case is ScheduledTaskFailure:
                self.error = error.localizedDescription
            case let network as NetworkError:
                switch network {
                case .missingBearerToken,
                     .apiError(statusCode: 400..<500, message: _, code: _),
                     .httpError(statusCode: 400..<500, message: _):
                    self.error = network.localizedDescription
                default:
                    self.error = "Couldn’t confirm the save. Refresh Watchers before trying again."
                }
            default:
                self.error = "Couldn’t confirm the save. Refresh Watchers before trying again."
            }
        }
    }
}
