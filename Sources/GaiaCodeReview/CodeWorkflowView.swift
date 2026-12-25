import GaiaSDK
import SwiftUI

@MainActor
private final class WorkflowModel: ObservableObject {
    @Published private(set) var definitions = [CodeRoutine]()
    @Published private(set) var plan: CodeWorkflow?
    @Published private(set) var draft = [CodeWorkflow.Selection]()
    @Published private(set) var busy = false
    @Published private(set) var failure: String?
    @Published private(set) var ready = false

    func name(_ id: String) -> String { definitions.first { $0.id == id }?.name ?? id }

    func contains(_ id: String) -> Bool { draft.contains { $0.id == id } }

    func append(_ routine: CodeRoutine) {
        guard !busy, ready, draft.count < 8, !contains(routine.id),
            routine.requiresPassing.map(contains) ?? true else { return }
        draft.append(.init(routine))
    }

    func undo() {
        guard !busy, !draft.isEmpty else { return }
        draft.removeLast()
    }

    func toggle(_ prerequisite: String, for routine: CodeRoutine) {
        guard !busy, let index = draft.firstIndex(where: { $0.id == routine.id }),
            draft[..<index].contains(where: { $0.id == prerequisite }), prerequisite != routine.requiresPassing
        else { return }
        let after = draft[index].after
        draft[index] = .init(routine, after: after.contains(prerequisite)
            ? after.filter { $0 != prerequisite } : after + [prerequisite])
    }

    enum Action {
        case refresh
        case start([CodeWorkflow.Selection], UUID)
        case stop(CodeWorkflow)
        case open(CodeWorkflow.Step)
    }

    func perform(
        _ action: Action, api: CodeSessionsClient, catalog: CodeCapabilities, onRun: (CodeSession) -> Void
    ) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            switch action {
            case .refresh:
                let entries = try await api.routines()
                let current = try await api.workflow(catalog: catalog)
                try Task.checkCancellation()
                definitions = entries.filter { routine in
                    routine.canJoinWorkflow && catalog.targets.contains { $0.id == routine.targetId }
                }
                if current?.state == .running || draft.contains(where: { pending in
                    !definitions.contains { $0.id == pending.id && $0.revision == pending.revision }
                }) {
                    draft = []
                }
                plan = current
            case .start(let approved, let request):
                guard ready, draft == approved, plan?.state != .running else { return }
                plan = try await api.startWorkflow(approved, catalog: catalog, requestId: request)
                draft = []
            case .stop(let current):
                guard ready, plan?.id == current.id, plan?.state == .running else { return }
                plan = try await api.cancelWorkflow(current, catalog: catalog)
            case .open(let step):
                let snapshot = try await api.openWorkflowTask(step)
                if !Task.isCancelled { onRun(snapshot) }
            }
            failure = nil
            ready = true
        } catch {
            // A lost response could still mean work started. Read the server before another decision.
            ready = false
            plan = nil
            definitions = []
            draft = []
            failure = "Couldn’t confirm the workflow. Refresh to review current access and any work already started."
        }
    }
}

struct CodeWorkflowView: View {
    let api: CodeSessionsClient
    let catalog: CodeCapabilities
    let onRun: (CodeSession) -> Void
    @StateObject private var model = WorkflowModel()
    @State private var confirmingStart = false
    @State private var confirmingStop = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        List {
            if let failure = model.failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                Button("Refresh workflow") { request(.refresh) }
            } else if model.ready {
                if let plan = model.plan { latest(plan) }
                if model.plan?.state != .running { builder }
            } else {
                ProgressView("Loading workflow…")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.ready, model.plan?.state != .running, model.draft.count >= 2 {
                HStack {
                    Text("\(model.draft.count) selected").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Start workflow") { confirmingStart = true }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .confirmationDialog("Start \(model.draft.count) routines?", isPresented: $confirmingStart,
                                           titleVisibility: .visible) {
                            Button("Start workflow") { request(.start(model.draft, UUID())) }
                        } message: {
                            let names = model.draft.map { model.name($0.id) }.joined(separator: ", ")
                            Text("\(names)\nOnly approved instructions will run. Work continues after closing. No automatic publication.")
                        }
                }
                .padding()
                .background(.bar)
            }
        }
        .disabled(model.busy)
        .navigationTitle("Workflow")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem {
                if model.busy && model.ready {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Refresh workflow", systemImage: "arrow.clockwise") { request(.refresh) }
                        .disabled(model.busy)
                }
            }
        }
        .task(id: phase) {
            if phase == .active {
                confirmingStart = false
                confirmingStop = false
                await model.perform(.refresh, api: api, catalog: catalog, onRun: onRun)
            }
        }
    }

    private func request(_ action: WorkflowModel.Action) {
        Task { await model.perform(action, api: api, catalog: catalog, onRun: onRun) }
    }

    @ViewBuilder private func latest(_ plan: CodeWorkflow) -> some View {
        Section("Latest workflow · \(plan.state.rawValue.capitalized)") {
            if plan.state == .running {
                let finished = plan.steps.filter { ![.running, .waiting].contains($0.state) }.count
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView(value: Double(finished), total: Double(plan.steps.count))
                    Text("\(finished) of \(plan.steps.count) finished · Refresh for results")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            } else if plan.steps.contains(where: { $0.state == .running }) {
                Text("Tasks already started may continue. Refresh or check your sessions for the latest results.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(plan.steps) { step in
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.name(step.id)).font(.headline)
                    let detached = plan.state != .running && step.state == .running
                    Label(detached ? "Started separately" : step.state.rawValue.capitalized,
                          systemImage: detached ? "arrow.up.right.square" : icon(step.state))
                        .foregroundStyle(step.state == .failed ? Color.red : Color.secondary)
                    if !step.after.isEmpty {
                        Text("After \(step.after.map(model.name).joined(separator: ", "))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if step.taskId != nil {
                        Button("Open task") { request(.open(step)) }
                            .accessibilityLabel("Open \(model.name(step.id)) task")
                    }
                }
            }
            if plan.state == .running {
                Button("Cancel pending routines", role: .destructive) { confirmingStop = true }
                    .confirmationDialog("Cancel pending routines?", isPresented: $confirmingStop, titleVisibility: .visible) {
                        Button("Cancel pending routines", role: .destructive) { request(.stop(plan)) }
                        Button("Keep running", role: .cancel) {}
                    } message: {
                        Text("Already running tasks continue independently.")
                    }
            }
        }
    }

    @ViewBuilder private var builder: some View {
        Section("New workflow · \(model.draft.count) of 8") {
            Text("Choose 2–8 routines. Up to two run together. Add prerequisites first so dependent routines wait for passing checks.")
                .font(.callout).foregroundStyle(.secondary)
            ForEach(model.draft) { selection in
                if let definition = model.definitions.first(where: { $0.id == selection.id }) {
                    selected(definition, selection)
                }
            }
            if !model.draft.isEmpty {
                Button("Remove last routine", systemImage: "arrow.uturn.backward") { model.undo() }
            }
        }
        if model.draft.count < 8 {
            Section("Available routines") {
                if model.definitions.count < 2 {
                    Text("This workspace needs at least two approved routines.")
                }
                ForEach(model.definitions.filter { !model.contains($0.id) }) { routine in
                    let missing = routine.requiresPassing.flatMap { model.contains($0) ? nil : $0 }
                    Button {
                        model.append(routine)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(routine.name, systemImage: "plus.circle")
                            Text("\(routine.kind.capitalized) · \(routine.targetId)").font(.caption)
                            if let missing { Text("Add \(model.name(missing)) first").font(.footnote) }
                        }
                    }
                    .disabled(missing != nil)
                }
            }
        }
    }

    private func selected(_ definition: CodeRoutine, _ selection: CodeWorkflow.Selection) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(definition.name).font(.headline)
            if let host = catalog.targets.first(where: { $0.id == definition.targetId }) {
                Text("\(host.name) · \(host.branch) · \(host.host)").font(.caption).foregroundStyle(.secondary)
            }
            Text(definition.usesModel ? definition.model : "Checks only").font(.caption)
            if !definition.prompt.isEmpty { Text(verbatim: definition.prompt).font(.callout) }
            ForEach(Array(model.draft.prefix { $0.id != selection.id })) { prior in
                let required = prior.id == definition.requiresPassing
                Toggle(isOn: Binding(
                    get: { selection.after.contains(prior.id) },
                    set: { _ in model.toggle(prior.id, for: definition) }
                )) {
                    Text("After \(model.name(prior.id))\(required ? " (required)" : "")")
                }
                .disabled(required)
            }
        }
        .padding(.vertical, 4)
    }

    private func icon(_ status: CodeWorkflow.Step.Status) -> String {
        switch status {
        case .waiting: "clock"
        case .running: "play.circle"
        case .passed: "checkmark.circle"
        case .failed: "xmark.circle"
        case .blocked: "hand.raised"
        }
    }
}
