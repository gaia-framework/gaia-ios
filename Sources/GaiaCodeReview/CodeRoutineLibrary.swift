import GaiaSDK
import SwiftUI

public struct CodeRoutinesButton: View {
    private let api: CodeSessionsClient
    private let catalog: CodeCapabilities
    private let onRun: (CodeSession) -> Void
    @State private var showing = false
    @State private var started: CodeSession?

    public init(api: CodeSessionsClient, catalog: CodeCapabilities, onRun: @escaping (CodeSession) -> Void) {
        self.api = api
        self.catalog = catalog
        self.onRun = onRun
    }

    public var body: some View {
        if catalog.supportsRoutines {
            Button { showing = true } label: {
                Label("Routines", systemImage: "clock.arrow.2.circlepath")
                    #if os(macOS)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    #endif
            }
                .accessibilityIdentifier("code.routines")
                .sheet(
                    isPresented: $showing,
                    onDismiss: {
                        if let started {
                            self.started = nil
                            onRun(started)
                        }
                    }
                ) {
                    RoutineLibrary(api: api, catalog: catalog) {
                        guard showing else { return }
                        started = $0
                        showing = false
                    }
                }
        }
    }
}

private enum RoutineDecision: String, Identifiable {
    case run = "Run once"
    case create = "Schedule"
    case cancel = "Cancel schedule"
    var id: String { rawValue }
}

@MainActor private final class RoutineLibraryModel: ObservableObject {
    @Published var items: [CodeRoutine]?
    @Published var failure: String?
    struct Update {
        let id: String
        let message: String
    }

    @Published var status: Update?
    @Published private(set) var refreshing = false
    @Published var busy = false
    private var generation = UUID()

    func load(_ api: CodeSessionsClient) async {
        guard !busy else { return }
        let token = UUID()
        generation = token
        refreshing = true
        status = nil
        defer { if generation == token { refreshing = false } }
        do {
            let list = try await api.routines()
            guard generation == token, !Task.isCancelled else { return }
            items = list
            failure = nil
        } catch {
            guard generation == token, !Task.isCancelled else { return }
            items = nil
            failure = codeDenied(error) ? "You no longer have access to Code routines." : "Couldn’t load routines."
        }
    }

    func open(_ id: String, routine: CodeRoutine, api: CodeSessionsClient, onRun: (CodeSession) -> Void) async {
        guard !busy, !refreshing, failure == nil,
            let current = items?.first(where: { $0.id == routine.id && $0.revision == routine.revision }),
            current.recentRuns?.contains(where: { $0.id == id }) == true
        else { return }
        generation = UUID()
        busy = true
        status = nil
        defer { busy = false }
        do {
            let result = try await api.openRun(id: id, of: current)
            if !Task.isCancelled { onRun(result) }
        } catch {
            if codeDenied(error) { items = nil }
            failure = "Couldn’t open that run. Refresh to check availability."
        }
    }

    func perform(
        _ decision: RoutineDecision, routine: CodeRoutine, bounds: CodeRoutine.Bounds?,
        api: CodeSessionsClient, onRun: (CodeSession) -> Void
    ) async {
        guard !busy, !refreshing, failure == nil,
            items?.contains(where: {
                $0.id == routine.id && $0.revision == routine.revision && $0.schedule?.id == routine.schedule?.id
                    && $0.prerequisiteReady == routine.prerequisiteReady
            }) == true
        else { return }
        generation = UUID()
        busy = true
        status = nil
        defer { busy = false }
        do {
            switch decision {
            case .run:
                onRun(try await api.start(routine, requestId: UUID()))
            case .create:
                guard let bounds else { return }
                items = try await api.schedule(routine, bounds: bounds, requestId: UUID())
                status = Update(id: routine.id, message: "Schedule created for \(routine.name).")
            case .cancel:
                items = try await api.cancelSchedule(routine, requestId: UUID())
                status = Update(id: routine.id, message: "Schedule canceled. Any active run continues.")
            }
        } catch NetworkError.httpError(409, _), NetworkError.apiError(409, _, _) {
            failure = "This routine changed or is already running. Reload before deciding again."
        } catch {
            if codeDenied(error) {
                items = nil
                failure = "You no longer have access to Code routines."
            } else {
                failure = "No confirmation received. Check the session list or schedule before trying again."
            }
        }
    }
}

private struct RoutineLibrary: View {
    let api: CodeSessionsClient
    let catalog: CodeCapabilities
    let onRun: (CodeSession) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @StateObject private var model = RoutineLibraryModel()
    private enum Destination: Hashable { case workflow }

    var body: some View {
        NavigationStack {
            List {
                if let status = model.status {
                    Label(status.message, systemImage: "checkmark.circle").foregroundStyle(.secondary)
                }
                if let failure = model.failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                    Button("Reload routines") { Task { await model.load(api) } }
                } else if let entries = model.items {
                    if api.isPaired && catalog.supportsWorkflows {
                        NavigationLink(value: Destination.workflow) {
                            Label("Run a workflow", systemImage: "point.3.connected.trianglepath.dotted")
                        }
                        .accessibilityHint("Combine approved routines or review the latest workflow")
                        .accessibilityIdentifier("code.workflow")
                    }
                    if entries.isEmpty {
                        ContentUnavailableView(
                            "No approved routines", systemImage: "clock",
                            description: Text("Routines approved for your repositories will appear here."))
                    }
                    ForEach(entries) { routine in
                        NavigationLink(value: routine.id) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(routine.name).font(.headline)
                                Text("\(routine.kind.capitalized) · \(target(for: routine)?.name ?? routine.targetId)")
                                    .font(.subheadline).foregroundStyle(.secondary)
                                if routine.requiresPassing != nil {
                                    Label(
                                        routine.prerequisiteReady ? "Prerequisite passed" : "Waiting for checks",
                                        systemImage: routine.prerequisiteReady ? "checkmark.circle" : "clock"
                                    )
                                    .font(.caption)
                                }
                                if let schedule = routine.schedule {
                                    Label("\(schedule.remaining) remaining", systemImage: "calendar.badge.clock")
                                        .font(.caption).foregroundStyle(.tint)
                                }
                            }.padding(.vertical, 4)
                        }
                    }
                } else {
                    ProgressView("Loading routines…")
                }
            }
            .refreshable { await model.load(api) }
            .navigationDestination(for: Destination.self) { _ in
                if api.isPaired && catalog.supportsWorkflows {
                    CodeWorkflowView(api: api, catalog: catalog, onRun: onRun)
                }
            }
            .navigationDestination(for: String.self) { id in
                if let routine = model.items?.first(where: { $0.id == id }) {
                    RoutineDetail(api: api, routine: routine, target: target(for: routine), model: model, onRun: onRun)
                        .id(routine.revision + ":" + (routine.schedule?.id ?? ""))
                } else {
                    ContentUnavailableView(
                        "Routine unavailable", systemImage: "lock",
                        description: Text("Go back to refresh the list."))
                }
            }
            .navigationTitle("Routines")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }.disabled(model.busy)
                }
                ToolbarItem {
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.load(api) } }
                        .disabled(model.busy)
                }
            }
        }
        .privacySensitive()
        .interactiveDismissDisabled(model.busy)
        .task(id: phase) { if phase == .active { await model.load(api) } }
        #if os(macOS)
            .frame(minWidth: 520, minHeight: 520)
        #endif
    }

    private func target(for routine: CodeRoutine) -> CodeCapabilities.Target? {
        catalog.targets.first { $0.id == routine.targetId }
    }
}

private struct RoutineDetail: View {
    let api: CodeSessionsClient
    let routine: CodeRoutine
    let target: CodeCapabilities.Target?
    @ObservedObject var model: RoutineLibraryModel
    let onRun: (CodeSession) -> Void
    @State private var interval = "1440"
    @State private var count = "3"
    @State private var decision: RoutineDecision?
    @State private var scheduling = false
    private enum TimingField { case interval, count }
    @FocusState private var timingFocus: TimingField?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var phase

    private var bounds: CodeRoutine.Bounds? {
        guard let minutes = Int(interval), let runs = Int(count) else { return nil }
        return CodeRoutine.Bounds(intervalMinutes: minutes, limit: runs)
    }

    var body: some View {
        Form {
            Section("Approved routine") {
                Text(routine.name).font(.headline)
                LabeledContent("Type", value: routine.kind.capitalized)
                LabeledContent("Repository", value: target?.name ?? routine.targetId)
                if let target {
                    LabeledContent("Branch", value: target.branch)
                    LabeledContent("Host", value: target.host)
                }
                LabeledContent("Model", value: routine.usesModel ? routine.model : "No model · checks only")
            }
            if let prerequisite = routine.requiresPassing {
                Section("Required checks") {
                    Text(model.items?.first { $0.id == prerequisite }?.name ?? prerequisite).font(.headline)
                    Label(
                        routine.prerequisiteReady ? "Latest run passed" : "The latest run must pass before starting.",
                        systemImage: routine.prerequisiteReady ? "checkmark.circle" : "clock")
                    Button("Refresh checks") { Task { await model.load(api) } }.disabled(model.busy)
                }
            }
            instructions
            if let status = model.status, status.id == routine.id {
                Label(status.message, systemImage: "checkmark.circle")
            }
            if let failure = model.failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                Button("Reload routines") { Task { await model.load(api) } }
            } else {
                if let schedule = routine.schedule {
                    Section("Schedule") {
                        LabeledContent("Interval", value: "\(schedule.intervalMinutes) minutes")
                        LabeledContent("Remaining runs", value: String(schedule.remaining))
                        if let date = schedule.nextRun {
                            LabeledContent("Next run", value: date.formatted(date: .abbreviated, time: .shortened))
                        }
                        if !api.isPaired {
                            Button("Cancel schedule", role: .destructive) { decision = .cancel }
                        }
                    }
                }
                if model.busy {
                    ProgressView("Loading…")
                } else if target == nil || !routine.canStart {
                    Text("This routine can’t start with the current configuration.")
                } else {
                    Section {
                        if !api.isPaired && routine.schedule == nil {
                            if typeSize.isAccessibilitySize {
                                timingPicker.pickerStyle(.menu)
                            } else {
                                timingPicker.pickerStyle(.segmented)
                            }
                        }
                        if scheduling && !api.isPaired {
                            timing
                            Button("Schedule") {
                                timingFocus = nil
                                decision = .create
                            }.disabled(bounds == nil)
                                .buttonStyle(.borderedProminent)
                        } else {
                            Button("Run once") { decision = .run }.buttonStyle(.borderedProminent)
                        }
                        if api.isPaired {
                            Text("Manage schedules in GAIA Assistant.").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let runs = routine.recentRuns, !runs.isEmpty {
                Section("Recent runs") {
                    ForEach(runs) { run in
                        Button {
                            Task { await model.open(run.id, routine: routine, api: api, onRun: onRun) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(run.state.capitalized).font(.headline)
                                    if let date = run.updated {
                                        Text("Updated \(date.formatted(date: .abbreviated, time: .shortened))")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    savedCheckStatus(run.savedChecks).font(.callout)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(model.failure != nil)
                        .accessibilityHint("Open this run for review")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .disabled(model.busy || model.refreshing)
        .navigationTitle("Routine")
        .onChange(of: model.refreshing) { _, refreshing in if refreshing { decision = nil } }
        .onChange(of: phase) { _, phase in if phase != .active { decision = nil } }
        .onChange(of: scheduling) { timingFocus = nil }
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                if timingFocus != nil {
                    Spacer()
                    if timingFocus == .interval {
                        Button("Next") { timingFocus = .count }
                    }
                    Button("Done") { timingFocus = nil }
                }
            }
        }
        #endif
        .sheet(item: $decision) { action in
            NavigationStack {
                Form {
                    Section("Run details") {
                        Text(verbatim: confirmation(action)).fixedSize(horizontal: false, vertical: true)
                    }
                    instructions
                }
                .formStyle(.grouped)
                .navigationTitle("Confirm routine")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Back") { decision = nil }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(action.rawValue, role: action == .cancel ? .destructive : nil) {
                            let selected = bounds
                            decision = nil
                            Task {
                                await model.perform(action, routine: routine, bounds: selected, api: api, onRun: onRun)
                            }
                        }.disabled(model.busy || model.refreshing || model.failure != nil || phase != .active)
                    }
                }
            }
            .privacySensitive()
            #if os(macOS)
                .frame(minWidth: 470, minHeight: 390)
            #endif
        }
    }

    @ViewBuilder private func savedCheckStatus(_ result: String) -> some View {
        switch result {
        case "passed": Label("Saved checks passed", systemImage: "checkmark.circle").foregroundStyle(.green)
        case "failed": Label("Saved checks failed", systemImage: "xmark.circle").foregroundStyle(.red)
        default:
            Label("No confirmed result · Open run for details", systemImage: "questionmark.circle").foregroundStyle(
                .secondary)
        }
    }

    private var instructions: some View {
        Section("Approved instructions") {
            if !routine.usesModel && routine.prompt.isEmpty {
                Text("Runs the repository’s configured checks.")
            } else {
                Text(verbatim: routine.prompt).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Text("No automatic commit, push or publication.").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var timingPicker: some View {
        Picker("When", selection: $scheduling) {
            Text("Run once").tag(false)
            Text("Schedule").tag(true)
        }
    }

    @ViewBuilder private var timing: some View {
        Group {
            LabeledContent("Every (minutes)") {
                TextField("1440", text: $interval)
                    .accessibilityIdentifier("routine.interval")
                    .focused($timingFocus, equals: .interval)
            }
            LabeledContent("Maximum runs") {
                TextField("3", text: $count)
                    .accessibilityIdentifier("routine.count")
                    .focused($timingFocus, equals: .count)
            }
        }
        .multilineTextAlignment(.trailing)
        #if os(iOS)
            .keyboardType(.numberPad)
        #endif
        Text("Use 60–10,080 minutes and 1–30 runs.").font(.footnote)
            .foregroundStyle(bounds == nil ? Color.orange : Color.secondary)
    }

    private func confirmation(_ action: RoutineDecision) -> String {
        let destination =
            target.map { "\($0.name) (\(routine.targetId)) · \($0.branch) · \($0.host)" } ?? routine.targetId
        let execution = routine.usesModel ? routine.model : "Checks only · no model"
        let summary = "\(routine.name)\n\(destination)\n\(execution)"
        switch action {
        case .run: return summary + "\nOne run. Existing schedules stay unchanged."
        case .create: return summary + "\nEvery \(interval) minutes, up to \(count) runs."
        case .cancel:
            return summary + "\nCancel the remaining \(routine.schedule?.remaining ?? 0) runs. Active work continues."
        }
    }
}
