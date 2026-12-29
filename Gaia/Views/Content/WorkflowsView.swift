import GaiaSDK
import SwiftUI
import UniformTypeIdentifiers

private typealias GraphObject = [String: JSONValue]

private struct WorkflowTemplateFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(template: GaiaWorkflowTemplate) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        data = try encoder.encode(template)
    }

    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents, contents.count <= 512 * 1024 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        data = contents
    }

    func fileWrapper(configuration _: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

func formattedJSON(_ value: JSONValue) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? encoder.encode(value) else { return "" }
    return String(decoding: data, as: UTF8.self)
}

@MainActor final class WorkflowAction: ObservableObject {
    @Published var busy = false
    @Published var error: String?
    @Published var notice: String?
    private let authority = OAuthCredentialState.shared.snapshot().authority
    private var keys: [String: String] = [:]

    private var presentationID = UUID()

    func leaveScreen() { presentationID = UUID() }

    func run<Result>(_ action: String, operation: @escaping @MainActor (String) async throws -> Result,
                     present: @escaping @MainActor (Result) -> Void) {
        let origin = presentationID
        run(action) { key in
            let result = try await operation(key)
            guard origin == self.presentationID, self.authority == OAuthCredentialState.shared.currentAuthority else { return }
            present(result)
        }
    }

    func run(_ action: String, operation: @escaping @MainActor (String) async throws -> Void) {
        guard !busy, authority == OAuthCredentialState.shared.snapshot().authority else { return }
        busy = true
        error = nil
        notice = nil
        let key = keys[action] ?? UUID().uuidString
        keys[action] = key
        Task {
            defer { busy = false }
            do {
                try await operation(key)
                keys.removeValue(forKey: action)
            } catch is CancellationError { /* Cancellation needs no error message. */ } catch { self.error = error.localizedDescription }
        }
    }
}

private struct WorkflowFeedback: View {
    @ObservedObject var action: WorkflowAction

    var body: some View {
        if let error = action.error { Text(error).foregroundStyle(.red).accessibilityLabel("Error. " + error) }
        if let notice = action.notice { Text(notice).foregroundStyle(.secondary) }
        if action.busy { ProgressView() }
    }
}

struct WorkflowsView: View {
    let service: WorkflowsService
    let destination: AppRouter.WorkflowDestination?
    let navigate: (AppRouter.WorkflowDestination) -> Void
    @State private var items: [GaiaWorkflow] = []
    @State private var loadingLibrary = true
    @State private var libraryFailed = false
    @State private var cursor: String?
    @State private var filter = "active"
    @State private var name = ""
    @State private var project = ""
    @State private var search = ""
    @State private var adding = false
    @State private var importing = false
    @State private var importedTemplate: GaiaWorkflowTemplate?
    @State private var bindings: [String: String] = [:]
    @StateObject private var action = WorkflowAction()

    var body: some View {
        switch destination {
        case .definition(let id): WorkflowEditor(service: service, id: id, navigate: navigate).id(id)
        case .execution(let id): WorkflowRunView(navigate: navigate, service: service, id: id).id(id)
        case nil: library
        }
    }

    private var library: some View {
        List {
            WorkflowFeedback(action: action)
            Picker("Status", selection: $filter) {
                Text("Active").tag("active")
                Text("Archived").tag("archived")
                Text("All").tag("all")
            }.pickerStyle(.segmented)
            if let importedTemplate {
                Section("Import template") {
                    Text(importedTemplate.name).font(.headline)
                    TextField("New workflow name", text: $name)
                    projectPicker
                    WorkflowTemplateBindingFields(service: service, template: importedTemplate,
                        projectId: project.isEmpty ? nil : project, values: $bindings)
                    Button("Create draft from template") {
                        action.run("import") { _ in
                            var replacements: GraphObject = [:]
                            for slot in importedTemplate.slots {
                                let text = bindings[slot.id] ?? ""
                                if slot.type == "json" {
                                    replacements[slot.id] = try JSONDecoder().decode(
                                        JSONValue.self, from: Data(text.utf8))
                                } else if slot.type == "number", let number = Int(text) {
                                    replacements[slot.id] = .number(Double(number))
                                } else {
                                    replacements[slot.id] = .string(text)
                                }
                            }
                            let item = try await service.importTemplate(
                                importedTemplate, bindings: replacements, name: name,
                                projectId: project.isEmpty ? nil : project)
                            updateSavedItem(item)
                            self.importedTemplate = nil
                            return item.id
                        } present: { navigate(.definition($0)) }
                    }.disabled(
                        action.busy || name.isEmpty
                            || importedTemplate.slots.contains { (bindings[$0.id] ?? "").isEmpty })
                    Button("Cancel import") { self.importedTemplate = nil }
                }
            }
            if adding {
                Section("New workflow") {
                    TextField("Workflow name", text: $name)
                    projectPicker
                    Button("Create workflow") {
                        action.run("create") { _ in
                            let id = "output-" + UUID().uuidString
                            let draft: GraphObject = [
                                "schemaVersion": .number(1), "entry": .string(id),
                                "nodes": .array([
                                    .object([
                                        "id": .string(id), "kind": .string("output"),
                                        "value": .object(["from": .string("input")]),
                                    ])
                                ]), "edges": .array([]),
                            ]
                            let item = try await service.create(
                                name: name, draft: draft, projectId: project.isEmpty ? nil : project)
                            updateSavedItem(item)
                            adding = false
                            name = ""
                            return item.id
                        } present: { navigate(.definition($0)) }
                    }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || action.busy)
                }
            }
            Section("Saved workflows") {
                ForEach(items) { item in
                    NavigationLink(value: GaiaTabShellView.MoreRoute.workflows(.definition(item.id))) {
                        VStack(alignment: .leading) {
                            Text(item.name).font(.headline)
                            Text(
                                item.status == "archived"
                                    ? "Archived" : item.publishedVersion.map { "Published v\($0)" } ?? "Draft only"
                            )
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                if let cursor {
                    Button("Load more workflows") { action.run("more") { _ in try await loadPage(after: cursor) } }
                        .disabled(action.busy)
                }
                if items.isEmpty && loadingLibrary { ProgressView("Loading workflows") }
                if libraryFailed {
                    Button("Retry saved workflows") { Task { await load() } }.disabled(loadingLibrary)
                }
                if items.isEmpty && !loadingLibrary && !libraryFailed && !action.busy && !adding && action.error == nil {
                    let emptyTitle: LocalizedStringKey = if search.isEmpty {
                        if filter == "archived" {
                            "No archived workflows"
                        } else {
                            "No saved workflows yet"
                        }
                    } else {
                        "No matching workflows"
                    }
                    ContentUnavailableView(
                        emptyTitle,
                        systemImage: "point.3.connected.trianglepath.dotted")
                }
            }
        }
        .navigationTitle("Workflows")
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search workflows")
        .toolbar {
            Button {
                importing = true
            } label: {
                Label("Import template", systemImage: "square.and.arrow.down")
            }
            Button {
                adding.toggle()
                importedTemplate = nil
                project = ""
            } label: {
                Label("New workflow", systemImage: "plus")
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: 512 * 1024 + 1) ?? Data()
                guard data.count <= 512 * 1024 else { throw CocoaError(.fileReadTooLarge) }
                let value = try JSONDecoder().decode(GaiaWorkflowTemplate.self, from: data)
                guard value.format == "gaia.workflow.template", value.formatVersion == 1, value.slots.count <= 512,
                      value.validTeamSlots
                else { throw CocoaError(.fileReadCorruptFile) }
                bindings = [:]
                importedTemplate = value
                project = ""
                adding = false
                name = value.name
            } catch { action.error = error.localizedDescription }
        }
        .onDisappear { action.leaveScreen() }
        .refreshable { await load() }
        .task(id: [filter, search]) {
            items = []
            cursor = nil
            loadingLibrary = true
            if !search.isEmpty { try? await Task.sleep(nanoseconds: 250_000_000) }
            guard !Task.isCancelled else { return }
            await load()
        }
    }

    private var projectPicker: some View {
        WorkflowRemotePicker(title: "Project", selection: project, scope: "projects", clearLabel: "Personal",
            load: { try await service.availableProjects().map { .init(id: $0.id, label: $0.name, detail: $0.id) } }
        ) { item in
            let newProject = item?.id ?? ""
            if project != newProject, let template = importedTemplate {
                template.clearProjectBindings(&bindings)
            }
            project = newProject
        }
    }

    private func updateSavedItem(_ item: GaiaWorkflow) {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (filter == "all" || filter == item.status),
            query.isEmpty || item.name.localizedCaseInsensitiveContains(query) else {
            items.removeAll { $0.id == item.id }
            return
        }
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = item
        } else {
            items.insert(item, at: 0)
        }
    }

    private func load() async {
        loadingLibrary = true
        action.error = nil
        libraryFailed = false
        do { try await loadPage() } catch {
            if !Task.isCancelled {
                libraryFailed = true
                action.error = error.localizedDescription
            }
        }
        if !Task.isCancelled { loadingLibrary = false }
    }

    private func loadPage(after: String? = nil) async throws {
        let expected = filter
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let page = try await service.listPage(
            status: expected == "all" ? nil : expected,
            search: query.isEmpty ? nil : query, cursor: after)
        try Task.checkCancellation()
        guard filter == expected, search.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
        if after == nil {
            items = page.workflows
        } else {
            items.append(contentsOf: page.workflows.filter { row in !items.contains(where: { $0.id == row.id }) })
        }
        cursor = page.nextCursor
    }
}

private let knownSteps = [
    "tool", "agent", "condition", "decision", "timer", "transform", "device", "notification", "subworkflow", "parallel",
    "forEach", "output",
]

private struct WorkflowEditor: View {
    let service: WorkflowsService
    let id: String
    let navigate: (AppRouter.WorkflowDestination) -> Void
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var confirmArchive = false
    @State private var archiveAwaitingHistory = false
    @State private var focusedDesigner = false
    @State private var inspectingStep = false
    @State private var retiring: GaiaWorkflowBinding?
    @State private var workflow: GaiaWorkflow?
    @State private var conflictingDraft: GaiaWorkflow?
    @State private var reviewPublication = false
    @State private var pendingPublication: (revision: Int, key: String)?
    @State private var graph: GraphObject = [:]
    @State private var resources: GraphObject = [:]
    @State private var capabilities: GaiaWorkflowCapabilities?
    private enum HistoryState { case loading, ready, failed }
    @State private var historyState = HistoryState.loading
    @State private var historyGeneration = 0
    @State private var versions: [GaiaWorkflowVersion] = []
    @State private var executions: [GaiaWorkflowExecution] = []
    @State private var executionCursor: String?
    @State private var triggers: [GaiaWorkflowBinding] = []
    @State private var selected = ""
    @State private var kind = "output"
    @State private var tab = "Design"
    @State private var input = "{}"
    @State private var runtime = ""
    @State private var version = 0
    @State private var exported: WorkflowTemplateFile?
    @State private var exporting = false
    @State private var triggerKind = "watcher"
    @State private var triggerId = ""
    @State private var eventType = ""
    @State private var stream = ""
    @State private var watcherMode = "per-match"
    @State private var recurrence = ""
    @State private var catchUpLimit = 1
    @State private var repository = ""
    @State private var repositoryId = ""
    @State private var installationId = ""
    @State private var githubAction = ""
    @State private var timezone = TimeZone.current.identifier
    @State private var bindingMapping = "{}"
    @StateObject private var action = WorkflowAction()

    private var nodes: [GraphObject] { graph["nodes"]?.arrayValue?.compactMap(\.objectValue) ?? [] }

    private var edges: [GraphObject] { graph["edges"]?.arrayValue?.compactMap(\.objectValue) ?? [] }

    private var supportedSteps: [String] {
        capabilities?.nodeKinds.filter { knownSteps.contains($0) } ?? []
    }

    private var editable: Bool {
        workflow?.status == "active" && supportsDefinition(graph)
    }

    private func supportsDefinition(_ definition: GraphObject) -> Bool {
        guard capabilities?.schemaVersions.contains(1) == true, definition["schemaVersion"] == .number(1),
            let nodes = definition["nodes"]?.arrayValue, let edges = definition["edges"]?.arrayValue,
            edges.allSatisfy({ $0.objectValue != nil }) else { return false }
        return nodes.allSatisfy { supportedSteps.contains($0.objectValue?["kind"]?.stringValue ?? "") }
    }

    private var canRunPublishedPin: Bool {
        guard hasPublishedPin, let snapshot = versions.first(where: { $0.version == version }) else { return false }
        return supportsDefinition(snapshot.definition)
    }

    var body: some View {
        Form {
            WorkflowFeedback(action: action)
            if let workflow {
                if let conflictingDraft {
                    Section("Server draft revision \(conflictingDraft.revision)") {
                        graphComparison(conflictingDraft.draft, label: "Server draft")
                        Button("Use server draft") {
                            self.workflow = conflictingDraft
                            graph = conflictingDraft.draft
                            resources = conflictingDraft.resourceBindings ?? [:]
                            selected = graph["entry"]?.stringValue ?? ""
                            self.conflictingDraft = nil
                            action.error = nil
                        }
                        Button("Keep my local edits") {
                            self.workflow = conflictingDraft
                            self.conflictingDraft = nil
                            action.error = nil
                        }
                    }
                }
                Section {
                    Picker("Section", selection: $tab) {
                        ForEach(["Design", "Versions", "Triggers", "Runs"], id: \.self) { Text($0) }
                    }.pickerStyle(.segmented)
                } header: {
                    if workflow.status == "archived" {
                        Label("Archived · Revision \(workflow.revision)", systemImage: "archivebox")
                            .textCase(nil)
                            .accessibilityIdentifier("workflow-archived-status")
                    }
                }
                switch tab {
                case "Design":
                    if workflow.status != "archived" {
                        Section("Draft revision \(workflow.revision)") {
                            if editable { draftActions(workflow) }
                            Button("Export saved draft as template") { export(nil) }
                                .disabled(workflow.draft != graph || (workflow.resourceBindings ?? [:]) != resources)
                        }.disabled(action.busy)
                    }
                    Section("Workflow graph") {
                        inlineDiagram
                        Button("Expand designer") { focusedDesigner = true }
                    }
                    if editable {
                        Section("Steps") {
                            stepList
                            if !selected.isEmpty { Button("Configure selected step") { inspectingStep = true } }
                        }
                        Section {
                            DisclosureGroup("Resource slots") {
                                WorkflowResourceSlots(resources: $resources, service: service)
                            }
                        }
                    } else {
                        Section {
                            DisclosureGroup("Read-only definition") {
                                Text(formattedJSON(.object(graph))).font(.callout.monospaced()).textSelection(.enabled)
                            }
                        }
                    }
                case "Versions": versionSection
                case "Triggers": triggerSection
                default: runSection
                }
                if (tab == "Runs" || tab == "Triggers") && editable && !canRunPublishedPin {
                    Section {
                        Text(hasPublishedPin ? "This version needs a newer app or server to run."
                            : "Choose a published version before starting a run or adding a trigger.")
                        Button("View versions") { tab = "Versions" }
                    }
                }
            } else if action.error == nil {
                ProgressView("Loading workflow")
            } else {
                Button("Retry loading workflow") { action.run("load") { _ in try await load() } }.disabled(action.busy)
            }
        }
        .onDisappear { action.leaveScreen() }
        .navigationTitle(workflow?.name ?? "Workflow")
        .fullScreenCover(isPresented: $focusedDesigner) {
            NavigationStack {
                designer
                    .padding()
                    .navigationTitle(workflow?.name ?? "Workflow designer")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) { Button("Done") { focusedDesigner = false } }
                        ToolbarItem(placement: .topBarTrailing) { Button("Steps") { inspectingStep = true } }
                    }
                    .sheet(isPresented: $inspectingStep) { inspectorSheet }
            }
        }
        .sheet(
            isPresented: Binding(
                get: { inspectingStep && !focusedDesigner }, set: { if !$0 { inspectingStep = false } })
        ) {
            inspectorSheet
        }
        .toolbar {
            if workflow?.status == "active" {
                Button {
                    confirmArchive = true
                } label: {
                    Label("Archive workflow", systemImage: "archivebox")
                }
                .disabled(action.busy || conflictingDraft != nil || archiveAwaitingHistory)
            } else if workflow?.status == "archived" {
                Button {
                    export(nil)
                } label: {
                    Label("Export saved draft as template", systemImage: "square.and.arrow.up")
                }
                .help("Export saved draft as template")
                .disabled(action.busy)
            }
        }
        .alert("Archive workflow?", isPresented: $confirmArchive, presenting: workflow) { item in
            Button("Archive", role: .destructive) { archive(item) }
            Button(dismissing: "Cancel", role: .cancel)
        } message: { item in
            Text(
                item.draft == graph && (item.resourceBindings ?? [:]) == resources
                    ? "Archiving is permanent and stops new executions. You can still browse history and export templates."
                    : "Archiving discards your unsaved edits and permanently stops editing and new executions. History and exports stay available."
            )
        }
        .fileExporter(
            isPresented: $exporting, document: exported, contentType: .json, defaultFilename: "GAIA-workflow.json"
        ) { result in
            if case .failure(let error) = result { action.error = error.localizedDescription }
        }
        .task { do { try await load() } catch { if !Task.isCancelled { action.error = error.localizedDescription } } }
    }

    @ViewBuilder private func draftActions(_ workflow: GaiaWorkflow) -> some View {
        Button("Save draft") {
            action.run("save") { _ in
                _ = try await save()
                action.notice = "Draft saved."
            }
        }
        Button("Validate") { action.run("validate") { _ in _ = try await validate() } }
        publicationAction(workflow)
    }

    @ViewBuilder private func publicationAction(_ workflow: GaiaWorkflow) -> some View {
        Button(workflow.publishedVersion == nil ? "Publish first version" : "Publish new version") {
            if let snapshot = versions.first(where: { $0.version == workflow.publishedVersion }),
                snapshot.definition != graph || (snapshot.resourceBindings ?? [:]) != resources
            {
                reviewPublication = true
            } else {
                publish()
            }
        }.disabled(workflow.publishedVersion != nil && historyState != .ready)
        if reviewPublication, let snapshot = versions.first(where: { $0.version == workflow.publishedVersion }) {
            graphComparison(snapshot.definition, label: "Version \(snapshot.version)")
            if (snapshot.resourceBindings ?? [:]) != resources {
                DisclosureGroup("Resource binding changes") {
                    Text("Published").font(.caption)
                    Text(formattedJSON(.object(snapshot.resourceBindings ?? [:]))).textSelection(.enabled)
                    Text("Draft").font(.caption)
                    Text(formattedJSON(.object(resources))).textSelection(.enabled)
                }
            }
            Button("Publish changes") { publish() }
            Button("Keep editing") { reviewPublication = false }
        }
    }

    @ViewBuilder private var stepList: some View {
        ForEach(nodes, id: \.selfIdentifier) { node in
            let key = node["id"]?.stringValue ?? ""
            Button {
                selected = key
            } label: {
                HStack {
                    VStack(alignment: .leading) {
                        Text(node.workflowStepTitle)
                        Text(key).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if selected == key { Image(systemName: "checkmark").accessibilityHidden(true) }
                }
            }
            .accessibilityAddTraits(selected == key ? .isSelected : [])
        }
        Picker("Step type", selection: $kind) {
            ForEach(supportedSteps, id: \.self) { Text($0 == "forEach" ? "For each" : $0.capitalized).tag($0) }
        }
        Button("Add step") {
            addStep()
            inspectingStep = true
        }.disabled(!supportedSteps.contains(kind))
    }

    private var designer: some View {
        let documentId = workflow?.id ?? id
        return WorkflowGraphDesigner(documentId: documentId, graph: $graph, selected: $selected, editable: editable) {
            inspectingStep = true
        }
        .id(documentId)
    }

    @ViewBuilder private var inlineDiagram: some View {
        if !editable, nodes.count == 1, let step = nodes.first, !step.selfIdentifier.isEmpty,
           graph["edges"]?.arrayValue?.isEmpty == true, (graph["groups"]?.arrayValue ?? []).isEmpty {
            Button {
                selected = step.selfIdentifier
                inspectingStep = true
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(step.workflowStepTitle)
                        if graph["entry"]?.stringValue == step.selfIdentifier {
                            Text("Entry step").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Image(systemName: "info.circle").foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Inspect this step")
            .accessibilityIdentifier("workflow-readonly-step")
        } else {
            designer.frame(minHeight: 330)
        }
    }

    @ViewBuilder private var stepInspector: some View {
        if let node = nodes.first(where: { $0["id"]?.stringValue == selected }) {
            let nodeID = node.selfIdentifier
            let currentNode = Binding(
                get: { nodes.first { $0.selfIdentifier == nodeID } ?? node },
                set: replace
            )
            WorkflowStepEditor(
                node: currentNode, allNodes: nodes, edges: edges, functions: capabilities?.functions ?? [],
                inputSchema: graph["inputSchema"], resources: resources, service: service,
                parentId: id, projectId: workflow?.projectId,
                entry: graph["entry"]?.stringValue ?? "",
                route: route, setEntry: { graph["entry"] = .string(selected) }, remove: removeSelected
            )
            .id(selected)
        }
    }

    @ViewBuilder private var inspectorSheet: some View {
        let inspector = NavigationStack {
            Form {
                if editable {
                    stepInspector
                    Section {
                        DisclosureGroup("All steps") { stepList }
                    }
                } else {
                    readOnlyInspector
                }
            }
            .navigationTitle("Workflow steps")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { inspectingStep = false } }
        }
        if horizontalSizeClass == .compact && !ProcessInfo.processInfo.isiOSAppOnMac {
            inspector.presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        } else if dynamicTypeSize.isAccessibilitySize {
            inspector.presentationSizing(.page)
        } else {
            inspector.presentationSizing(.form)
        }
    }

    @ViewBuilder private var readOnlyInspector: some View {
        if nodes.isEmpty {
            ContentUnavailableView("No steps", systemImage: "point.3.connected.trianglepath.dotted")
        } else {
            let choices = nodes.map { node in
                WorkflowChoice(id: node.selfIdentifier, label: node.workflowStepTitle, detail: node.selfIdentifier)
            }
            Section("Read-only step") {
                if choices.count == 1, let only = choices.first, only.id == selected {
                    LabeledContent("Step", value: only.label)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("workflow-inspected-step")
                } else {
                    WorkflowResourcePicker(title: "Step", selection: selected, catalog: .available(choices)) { choice in
                        if let choice { selected = choice.id }
                    }
                }
                if let node = nodes.first(where: { $0.selfIdentifier == selected }) {
                    Text(formattedJSON(.object(node))).font(.callout.monospaced()).textSelection(.enabled)
                        .accessibilityIdentifier("workflow-inspected-definition")
                }
            }
        }
    }

    @ViewBuilder private var versionSection: some View {
        Section("Published versions") {
            switch historyState {
            case .loading: ProgressView("Loading published versions")
            case .failed:
                Text("Published versions could not be loaded.").foregroundStyle(.secondary)
                Button("Retry versions") { action.run("versions") { _ in try await reloadVersions() } }
                    .disabled(action.busy)
            case .ready:
                if versions.isEmpty {
                    Text("No published versions yet.").foregroundStyle(.secondary)
                    if editable { Text("Publish the draft to start runs or add triggers.") }
                } else if let latest = versions.first {
                    Text("Latest published version is \(latest.version).").foregroundStyle(.secondary)
                    if hasPublishedPin { Text("New runs and new triggers use version \(version).").foregroundStyle(.secondary) }
                }
            }
            if editable, let workflow { publicationAction(workflow).disabled(action.busy) }
            ForEach(historyState == .ready ? versions : []) { item in
                DisclosureGroup("Version \(item.version)") {
                    if version == item.version {
                        Label("Selected version", systemImage: "checkmark")
                    } else if editable {
                        Button("Select version \(item.version)") { version = item.version }
                    }
                    Text(item.createdAt).font(.caption)
                    Button("Export version as template") { export(item.version) }
                    DisclosureGroup("Definition") {
                        Text(formattedJSON(.object(item.definition))).font(.caption.monospaced()).textSelection(.enabled)
                    }
                    if editable {
                        Button("Use this version as draft") {
                            graph = item.definition
                            resources = item.resourceBindings ?? [:]
                            selected = graph["entry"]?.stringValue ?? ""
                            tab = "Design"
                        }
                    }
                }
            }
        }
    }
    private var hasPublishedPin: Bool {
        historyState == .ready && versions.contains { $0.version == version }
    }

    @ViewBuilder private var versionPicker: some View {
        Picker("Version", selection: $version) { ForEach(versions) { Text("Version \($0.version)").tag($0.version) } }
        Picker("Runtime", selection: $runtime) {
            Text("Deployment default · " + (capabilities?.defaultProfile ?? "")).tag("")
            ForEach(capabilities?.runtimeProfiles ?? [], id: \.id) { Text($0.id).tag($0.id) }
        }
    }
    @ViewBuilder private var triggerSection: some View {
        Section("Configured triggers") {
            if triggers.isEmpty { Text("No triggers configured").foregroundStyle(.secondary) }
            ForEach(triggers) { row in
                DisclosureGroup((row.source["kind"]?.stringValue ?? "Trigger") + " · " + row.status) {
                    Text("Version \(row.version), generation \(row.generation)")
                    Text(formattedJSON(.object(row.source))).font(.caption.monospaced())
                    if workflow?.status == "active" && row.status != "retired" {
                        Button(row.status == "active" ? "Pause" : "Activate") {
                            action.run(row.id) { _ in
                                _ = try await service.pauseBinding(
                                    id, bindingId: row.id, paused: row.status == "active")
                                triggers = try await service.bindings(id)
                            }
                        }
                        Button("Retire trigger", role: .destructive) { retiring = row }
                    }
                }
            }
        }
        .alert(
            "Retire trigger?", isPresented: Binding(get: { retiring != nil }, set: { if !$0 { retiring = nil } }),
            presenting: retiring
        ) { row in
            Button("Retire", role: .destructive) {
                action.run("retire-" + row.id) { _ in
                    try await service.retireBinding(id, bindingId: row.id)
                    triggers = try await service.bindings(id)
                }
            }
            Button(dismissing: "Cancel", role: .cancel)
        } message: { _ in
            Text("This trigger will stop starting new executions. Its history stays available.")
        }
        if editable && canRunPublishedPin {
            Section("Add trigger") {
                versionPicker
                Picker("Source", selection: $triggerKind) {
                    Text("Watcher match").tag("watcher")
                    Text("Schedule").tag("schedule")
                    Text("Device event").tag("device_event")
                    Text("Webhook").tag("webhook")
                    Text("GitHub pull request").tag("github_webhook")
                }
                .onChange(of: triggerKind) { _, _ in
                    triggerId = ""
                    eventType = ""
                    stream = ""
                }
                if triggerKind == "schedule" {
                    TextField("Recurrence rule", text: $recurrence)
                    WorkflowResourcePicker(title: "Time zone", selection: timezone,
                        catalog: .available(TimeZone.knownTimeZoneIdentifiers.map { .init(id: $0, label: $0) })
                    ) { if let item = $0 { timezone = item.id } }
                    Stepper("Missed occurrences to run: \(catchUpLimit)", value: $catchUpLimit, in: 1...32)
                } else if triggerKind == "github_webhook" {
                    WorkflowRemotePicker(title: "GitHub installation", selection: installationId, scope: "github-installation",
                        load: { try await service.availableAccounts(provider: "github-installation").map {
                            .init(id: $0.id, label: $0.label, detail: $0.id)
                        } }
                    ) { item in
                        guard let item, item.id != installationId else { return }
                        installationId = item.id
                        repository = ""
                        repositoryId = ""
                    }
                    if !installationId.isEmpty {
                        WorkflowRemotePicker(title: "Repository", selection: repositoryId, scope: installationId,
                            load: { try await service.availableRepositories(installationId: installationId).map {
                                .init(id: $0.id, label: $0.fullName, detail: $0.id)
                            } }
                        ) { item in
                            guard let item else { return }
                            repositoryId = item.id
                            repository = item.label
                        }
                    }
                    TextField("Pull request action (optional)", text: $githubAction).textInputAutocapitalization(.never)
                } else {
                    if triggerKind == "watcher" {
                        WorkflowRemotePicker(title: "Watcher", selection: triggerId, scope: workflow?.projectId ?? "",
                            load: { try await service.availableWatchers(projectId: workflow?.projectId).map {
                                .init(id: $0.id, label: $0.title, detail: $0.source)
                            } }
                        ) { if let item = $0 { triggerId = item.id } }
                        Picker("Start executions", selection: $watcherMode) {
                            Text("Once per match").tag("per-match")
                            Text("Once per qualifying item").tag("per-item")
                        }
                        if watcherMode == "per-item" {
                            Text("Use item as the first field in the mapping path for a qualifying item.").font(
                                .caption)
                        }
                    } else if triggerKind == "device_event" {
                        WorkflowDevicePicker(service: service, selection: triggerId, slots: [:], event: true,
                            command: eventType, selectDevice: { device in
                                triggerId = device
                                eventType = ""
                                stream = ""
                            }, selectCommand: { event in
                                if eventType != event { eventType = event; stream = "" }
                            })
                        TextField("Stream key (optional)", text: $stream)
                    } else if triggerKind == "webhook" {
                        TextField("Webhook source ID", text: $triggerId).textInputAutocapitalization(.never)
                    }

                }
                Text("Input mapping (JSON)").font(.caption)
                TextEditor(text: $bindingMapping).font(.body.monospaced()).frame(minHeight: 65)
                Button("Add trigger", action: addTrigger).disabled(action.busy || !triggerConfigured)
            }
        }
    }

    private func addTrigger() {
        let mapping: [String: [String]]
        do {
            mapping = try JSONDecoder().decode([String: [String]].self, from: Data(bindingMapping.utf8))
        } catch {
            action.error = error.localizedDescription
            return
        }
        var source: GraphObject = ["kind": .string(triggerKind)]
        if triggerKind == "schedule" {
            source["recurrenceRule"] = .string(recurrence)
            source["timezone"] = .string(timezone)
            source["catchUpLimit"] = .number(Double(catchUpLimit))
        } else if triggerKind == "github_webhook" {
            source["event"] = .string("pull_request")
            source["repository"] = .string(repository)
            source["repositoryId"] = .string(repositoryId)
            source["installationId"] = .string(installationId)
            if !githubAction.isEmpty { source["action"] = .string(githubAction) }
        } else {
            source["id"] = .string(triggerId)
        }
        if triggerKind == "watcher" { source["mode"] = .string(watcherMode) }
        if triggerKind == "device_event" {
            source["event"] = .string(eventType)
            if !stream.isEmpty { source["streamKey"] = .string(stream) }
        }
        var body: GraphObject = [
            "version": .number(Double(version)), "source": .object(source),
            "mapping": .object(mapping.mapValues { .array($0.map(JSONValue.string)) }),
        ]
        if !runtime.isEmpty { body["runtimeProfile"] = .string(runtime) }
        action.run("bind-" + formattedJSON(.object(body))) { key in
            let row = try await service.bind(id, body: body, key: key)
            if !triggers.contains(where: { $0.id == row.id }) { triggers.insert(row, at: 0) }
        }
    }

    private var triggerConfigured: Bool {
        switch triggerKind {
        case "github_webhook": return !installationId.isEmpty && !repositoryId.isEmpty && !repository.isEmpty
        case "schedule": return !recurrence.isEmpty && !timezone.isEmpty
        case "device_event": return !triggerId.isEmpty && !eventType.isEmpty
        default: return !triggerId.isEmpty
        }
    }
    @ViewBuilder private var runSection: some View {
        if editable && canRunPublishedPin {
            Section("Start execution") {
                versionPicker
                Text("Execution input (JSON)").font(.caption)
                TextEditor(text: $input).font(.body.monospaced()).frame(minHeight: 60)
                Button("Start execution") {
                    action.run("start-\(version)-\(runtime)-\(input)") { key in
                        let value = try JSONDecoder().decode(JSONValue.self, from: Data(input.utf8))
                        let run = try await service.start(
                            id, input: value, version: version, runtimeProfile: runtime.isEmpty ? nil : runtime,
                            key: key)
                        executions.insert(run, at: 0)
                        return run.id
                    } present: { navigate(.execution($0)) }
                }.disabled(action.busy)
            }
        }
        Section("Execution history") {
            ForEach(executions) { run in
                NavigationLink(value: GaiaTabShellView.MoreRoute.workflows(.execution(run.id))) {
                    VStack(alignment: .leading) {
                        Text(run.status.capitalized)
                        Text(run.createdAt).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("workflow-run-\(run.id)")
            }
            if executions.isEmpty { Text("No executions yet").foregroundStyle(.secondary) }
            if let executionCursor {
                Button("Load more executions") {
                    action.run("more-runs") { _ in
                        let page = try await service.executionPage(workflowId: id, cursor: executionCursor)
                        executions.append(
                            contentsOf: page.executions.filter { row in !executions.contains(where: { $0.id == row.id })
                            })
                        self.executionCursor = page.nextCursor
                    }
                }.disabled(action.busy)
            }
        }
    }

    private func load() async throws {
        let item = try await service.get(id)
        async let catalog = service.capabilities(projectId: item.projectId)
        async let runs = service.executionPage(workflowId: id)
        async let bindings = service.bindings(id)
        let (caps, runsRead, triggersRead) = try await (catalog, runs, bindings)
        try Task.checkCancellation()
        workflow = item
        graph = item.draft
        resources = item.resourceBindings ?? [:]
        capabilities = caps

        if !supportedSteps.contains(kind) { kind = supportedSteps.first ?? "" }
        selected = graph["entry"]?.stringValue ?? ""
        executions = runsRead.executions
        executionCursor = runsRead.nextCursor
        triggers = triggersRead
        try await reloadVersions()
    }

    private func reloadVersions() async throws {
        historyGeneration += 1
        let generation = historyGeneration
        historyState = .loading
        do {
            let snapshots = try await service.versions(id).sorted { $0.version > $1.version }
            try Task.checkCancellation()
            guard generation == historyGeneration else { return }
            versions = snapshots
            version = GaiaWorkflowVersion.pinnedVersion(in: snapshots, preferred: version, latest: workflow?.publishedVersion) ?? 0
            historyState = .ready
            archiveAwaitingHistory = false
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard generation == historyGeneration else { return }
            historyState = .failed
        }
    }

    private func export(_ version: Int?) {
        action.run("export") { _ in
            let template = try await service.exportTemplate(id, version: version)
            return try WorkflowTemplateFile(template: template)
        } present: { file in
            exported = file
            exporting = true
        }
    }

    private func archive(_ item: GaiaWorkflow) {
        action.run("archive-\(item.revision)") { _ in
            do {
                showArchived(try await service.archive(item))
            } catch let error as NetworkError {
                switch error {
                case .httpError(412, _), .apiError(412, _, _):
                    let latest = try await service.get(id)
                    if latest.status == "archived" {
                        showArchived(latest)
                    } else if let publication = latest.publishedVersion, publication != item.publishedVersion {
                        if latest.revision == item.revision {
                            workflow = latest
                        } else {
                            conflictingDraft = latest
                        }
                        tab = "Versions"
                        archiveAwaitingHistory = true
                        action.error = "Version \(publication) was published before you archived this workflow. Review it and confirm Archive again."
                        try await reloadVersions()
                    } else {
                        conflictingDraft = latest
                        action.error = "The saved workflow changed. Review its latest revision before archiving."
                    }
                default: throw error
                }
            }
        }
    }

    private func showArchived(_ item: GaiaWorkflow) {
        workflow = item
        graph = item.draft
        resources = item.resourceBindings ?? [:]
        conflictingDraft = nil
        reviewPublication = false
    }

    private func validate() async throws -> Bool {
        let result = try await service.validate(id, draft: graph, resourceBindings: resources)
        action.notice =
            result.valid
            ? "Workflow is valid."
            : result.diagnostics.map { [$0.nodeId, $0.path, $0.message].compactMap { $0 }.joined(separator: " · ") }
                .joined(separator: "\n")
        return result.valid
    }

    @ViewBuilder private func graphComparison(_ previous: GraphObject, label: String) -> some View {
        DisclosureGroup(label) {
            Text(formattedJSON(.object(previous))).font(.caption.monospaced()).textSelection(.enabled)
        }
        DisclosureGroup("Your draft") {
            Text(formattedJSON(.object(graph))).font(.caption.monospaced()).textSelection(.enabled)
        }
    }

    private func publish() {
        action.run("publish") { _ in
            guard try await validate() else { return }
            let saved = try await save()
            let key = pendingPublication.flatMap { $0.revision == saved.revision ? $0.key : nil } ?? UUID().uuidString
            pendingPublication = (saved.revision, key)
            let result = try await service.publish(id, revision: saved.revision, key: key)
            pendingPublication = nil
            let published = saved.recordingPublication(result)
            self.workflow = published

            reviewPublication = false
            action.notice = "Published version \(result.version)."
            try await reloadVersions()
        }
    }

    private func save() async throws -> GaiaWorkflow {
        guard let workflow else { throw CancellationError() }
        if workflow.draft == graph && (workflow.resourceBindings ?? [:]) == resources { return workflow }
        do {
            let item = try await service.save(
                id, definition: graph, resourceBindings: resources, revision: workflow.revision)
            self.workflow = item

            return item
        } catch let error as NetworkError {
            switch error {
            case .httpError(412, _), .apiError(412, _, _):
                let latest = try await service.get(id)
                if latest.status == "archived" {
                    showArchived(latest)
                    throw CancellationError()
                }
                conflictingDraft = latest
            default: break
            }
            throw error
        }
    }

    private func replace(_ node: GraphObject) {
        guard let id = node["id"]?.stringValue, var entries = graph["nodes"]?.arrayValue,
            let index = entries.firstIndex(where: { $0.objectValue?["id"]?.stringValue == id })
        else { return }
        entries[index] = .object(node)
        graph["nodes"] = .array(entries)
    }

    private func route(_ outcome: String, _ to: String) {
        let prior = edges.first { $0["from"]?.stringValue == selected && $0["outcome"]?.stringValue == outcome }
        var updated = edges.filter { $0 != prior }
        if !to.isEmpty {
            var edge = prior ?? ["id": .string(UUID().uuidString)]
            edge["from"] = .string(selected)
            edge["outcome"] = .string(outcome)
            edge["to"] = .string(to)
            updated.append(edge)
        }
        graph["edges"] = .array(updated.map(JSONValue.object))
    }

    private func removeSelected() {
        let remaining = nodes.filter { $0["id"]?.stringValue != selected }
        let edgesLeft = edges.filter { $0["from"]?.stringValue != selected && $0["to"]?.stringValue != selected }
        graph["nodes"] = .array(remaining.map(JSONValue.object))
        graph["edges"] = .array(edgesLeft.map(JSONValue.object))
        if let groups = graph["groups"]?.arrayValue {
            graph["groups"] = .array(groups.map { group in
                guard var value = group.objectValue, let members = value["nodeIds"]?.arrayValue else { return group }
                value["nodeIds"] = .array(members.filter { $0 != .string(selected) })
                return .object(value)
            })
        }
        var layout = graph["layout"]?.objectValue
        layout?.removeValue(forKey: selected)
        if let layout { graph["layout"] = .object(layout) }
        if graph["entry"]?.stringValue == selected { graph["entry"] = remaining.first?["id"] ?? .string("") }
        selected = graph["entry"]?.stringValue ?? ""
    }

    private func addStep() {
        let id = kind + "-" + UUID().uuidString
        var node: GraphObject = ["id": .string(id), "kind": .string(kind)]
        let input: JSONValue = .object(["from": .string("input")])
        let empty: JSONValue = .object(["literal": .string("")])
        switch kind {
        case "subworkflow":
            node["workflowId"] = .string("")
            node["input"] = input
        case "parallel":
            node["branches"] = .array([])
            node["join"] = .string("all")
            node["maxConcurrency"] = .number(2)
        case "forEach":
            node["workflowId"] = .string("")
            node["items"] = input
            node["maxConcurrency"] = .number(2)
        case "timer": node["delayMs"] = .number(60000)
        case "decision": node["prompt"] = .string("Proceed?")
        case "condition":
            node["when"] = .object(["op": .string("eq"), "args": .array([input, .object(["literal": .bool(true)])])])
        case "tool":
            node["function"] = .object([
                "kind": .string("registered"), "name": .string(""),
            ])
            node["arguments"] = .object([:])
        case "device":
            node["deviceId"] = .string("")
            node["action"] = .string("")
            node["arguments"] = .object([:])
        case "agent": node["prompt"] = empty
        case "notification":
            node["title"] = empty
            node["body"] = input
        default: node["value"] = input
        }
        if let old = nodes.first(where: { $0["id"]?.stringValue == selected }) {
            if old["kind"] == .string("output"), let port = stepPorts(node).first {
                var updated = edges.map { edge -> GraphObject in
                    var next = edge
                    if next["to"] == .string(selected) { next["to"] = .string(id) }
                    return next
                }
                updated.append([
                    "id": .string(UUID().uuidString), "from": .string(id), "outcome": .string(port),
                    "to": .string(selected),
                ])
                graph["edges"] = .array(updated.map(JSONValue.object))
                if graph["entry"] == .string(selected) { graph["entry"] = .string(id) }
            } else if let port = stepPorts(old).first(where: { value in
                !edges.contains { $0["from"]?.stringValue == selected && $0["outcome"]?.stringValue == value }
            }) {
                route(port, id)
            }
        }
        graph["nodes"] = .array((nodes + [node]).map(JSONValue.object))
        if graph["entry"]?.stringValue?.isEmpty != false { graph["entry"] = .string(id) }
        selected = id
    }
}
extension Dictionary where Key == String, Value == JSONValue {
    var selfIdentifier: String { self["id"]?.stringValue ?? "" }

    var workflowLabel: String? {
        guard let label = self["label"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else { return nil }
        return label
    }

    var workflowStepTitle: String {
        if let label = workflowLabel { return label }
        return self["kind"]?.stringValue?.capitalized ?? selfIdentifier
    }
}


private struct WorkflowStepEditor: View {
    @Binding var node: GraphObject
    let allNodes: [GraphObject]
    let edges: [GraphObject]
    let functions: [GaiaWorkflowCapabilities.Function]
    let inputSchema: JSONValue?
    let resources: GraphObject
    let service: WorkflowsService
    let parentId: String
    let projectId: String?
    let entry: String
    let route: (String, String) -> Void
    let setEntry: () -> Void
    let remove: () -> Void
    @State private var confirmingRemoval = false
    @State private var raw = ""
    @State private var error: String?

    private var key: String { node["id"]?.stringValue ?? "" }

    private var kind: String { node["kind"]?.stringValue ?? "" }

    private var selectedFunction: GaiaWorkflowCapabilities.Function? {
        functions.first { $0.name == node["function"]?.objectValue?["name"]?.stringValue }
    }

    private var prior: [String: JSONValue] {
        let graph: GraphObject = [
            "entry": .string(entry), "nodes": .array(allNodes.map(JSONValue.object)), "edges": .array(edges.map(JSONValue.object))
        ]
        let positions = WorkflowCanvasGeometry.positions(graph)
        let sorted = allNodes.sorted { (positions[$0.selfIdentifier]?.x ?? 0) < (positions[$1.selfIdentifier]?.x ?? 0) }
        var ancestors: [String: Set<String>] = [:]
        for item in sorted {
            let parents = edges.filter { $0["to"]?.stringValue == item.selfIdentifier }.compactMap { $0["from"]?.stringValue }
            guard let first = parents.first else { continue }
            var guaranteed = (ancestors[first] ?? []).union([first])
            for parent in parents.dropFirst() { guaranteed.formIntersection((ancestors[parent] ?? []).union([parent])) }
            ancestors[item.selfIdentifier] = guaranteed
        }
        let available = ancestors[key] ?? []
        var schemas: [String: JSONValue] = [:]
        for step in allNodes where available.contains(step.selfIdentifier) {
            let name = step["function"]?.objectValue?["name"]?.stringValue
            schemas[step.selfIdentifier] =
                step["resultSchema"] ?? functions.first { $0.name == name }?.outputSchema ?? .null
        }
        return schemas
    }

    private func update(_ field: String, _ value: JSONValue) {
        var next = node
        next[field] = value
        node = next
    }

    private func mapping(_ name: String, _ label: String, type: String? = nil) -> some View {
        DisclosureGroup(label) {
            WorkflowValueMapping(
                schema: type.map { .object(["type": .string($0)]) }, inputSchema: inputSchema, prior: prior,
                value: node[name] ?? .object(["literal": .null])
            ) { update(name, $0) }
        }
    }

    private func field(_ key: String) -> Binding<String> {
        Binding(
            get: { node[key]?.stringValue ?? "" },
            set: { value in
                var next = node
                next[key] = .string(value)
                node = next
            })
    }

    var body: some View {
        Section("Step settings") {
            TextField("Step label", text: field("label"))
            switch kind {
            case "tool":
                WorkflowResourcePicker(title: "Function", selection: node["function"]?.objectValue?["name"]?.stringValue ?? "",
                    catalog: .available(functionChoices)) { choice in
                    guard let choice, node["function"]?.objectValue?["name"] != .string(choice.id) else { return }
                    var next = node
                    next["function"] = .object(["kind": .string("registered"), "name": .string(choice.id)])
                    next["arguments"] = .object([:])
                    next.removeValue(forKey: "accountSlot")
                    node = next
                }
                if let detail = selectedFunction?.description { Text(detail).font(.caption) }
                if let policy = selectedFunction?.approvalMode { LabeledContent("Approval policy", value: policy) }
                WorkflowArgumentFields(
                    schema: selectedFunction?.parameters, inputSchema: inputSchema, prior: prior,
                    arguments: node["arguments"]?.objectValue ?? [:]
                ) { update("arguments", .object($0)) }
                if selectedFunction?.accountSource != nil || node["accountSlot"] != nil { accountField }
                Toggle(
                    "Require approval",
                    isOn: Binding(
                        get: { node["requireApproval"]?.boolValue ?? false },
                        set: { value in
                            var next = node
                            next["requireApproval"] = .bool(value)
                            node = next
                        }))
            case "timer":
                TextField(
                    "Delay (milliseconds)",
                    text: Binding(
                        get: {
                            if case let .number(value)? = node["delayMs"] {
                                return Int(exactly: value).map(String.init) ?? String(value)
                            }
                            return ""
                        },
                        set: { value in
                            guard let ms = Int(value), ms >= 0 else { return }
                            var next = node
                            next["delayMs"] = .number(Double(ms))
                            node = next
                        })
                ).keyboardType(.numberPad)
            case "decision": TextField("Decision prompt", text: field("prompt"))
            case "agent":
                mapping("prompt", "Prompt", type: "string")
                WorkflowRemotePicker(title: "Model", selection: node["model"]?.stringValue ?? "", scope: "models",
                    clearLabel: "Deployment default", load: { try await service.availableModels().map {
                        .init(id: $0.id, label: $0.name, detail: $0.provider)
                    } }
                ) { setOptional("model", $0) }
                WorkflowRemotePicker(title: "Assistant", selection: node["assistantId"]?.stringValue ?? "", scope: "assistants",
                    clearLabel: "Default assistant", load: { try await service.availableAssistants().map {
                        .init(id: $0.id, label: $0.name, detail: $0.id)
                    } }
                ) { setOptional("assistantId", $0) }
                WorkflowTeamPicker(node: $node, service: service, projectId: projectId)
                agentTools
            case "device":
                WorkflowDevicePicker(service: service, selection: node["deviceId"]?.stringValue ?? "", slots: resources,
                    event: false, command: node["action"]?.stringValue ?? "", selectDevice: { id in
                        var next = node
                        next["deviceId"] = .string(id)
                        next["action"] = .string("")
                        node = next
                    }, selectCommand: { update("action", .string($0)) })
                WorkflowArgumentFields(
                    schema: nil, inputSchema: inputSchema, prior: prior,
                    arguments: node["arguments"]?.objectValue ?? [:]
                ) { update("arguments", .object($0)) }
            case "notification":
                mapping("title", "Notification title", type: "string")
                mapping("body", "Notification body", type: "string")
            case "transform", "output":
                mapping("value", "Value")
            case "condition":
                mapping("when", "Condition", type: "boolean")
            case "forEach", "subworkflow", "parallel":
                WorkflowChildSettings(node: node, parentId: parentId, projectId: projectId, service: service,
                    inputSchema: inputSchema, prior: prior, save: { node = $0 })
                if kind == "forEach" { mapping("items", "Items", type: "array") }
                if kind == "subworkflow" { mapping("input", "Child input") }
            default: EmptyView()
            }
            ForEach(stepPorts(node), id: \.self) { port in
                Picker(
                    "On " + port,
                    selection: Binding(
                        get: {
                            edges.first { $0["from"]?.stringValue == key && $0["outcome"]?.stringValue == port }?["to"]?
                                .stringValue ?? ""
                        }, set: { route(port, $0) })
                ) {
                    Text("Choose next step").tag("")
                    ForEach(allNodes.filter { $0.selfIdentifier != key }, id: \.selfIdentifier) { item in
                        Text(item.workflowLabel ?? item.selfIdentifier).tag(item.selfIdentifier)
                    }
                }
            }
            Button("Set as entry", action: setEntry).disabled(entry == key)
            DisclosureGroup("Step definition and mappings") {
                TextEditor(text: $raw).font(.caption.monospaced()).frame(minHeight: 140)
                if let error { Text(error).foregroundStyle(.red) }
                Button("Apply step definition") {
                    do {
                        let draft = try JSONDecoder().decode(GraphObject.self, from: Data(raw.utf8))
                        guard draft["id"] == node["id"], draft["kind"] == node["kind"] else {
                            self.error = "Keep this step’s ID and type."
                            return
                        }
                        error = nil
                        node = draft
                    } catch { self.error = error.localizedDescription }
                }
            }
            Button("Remove step", role: .destructive) { confirmingRemoval = true }
                .alert("Remove \(node.workflowStepTitle)?", isPresented: $confirmingRemoval) {
                    Button("Remove step", role: .destructive, action: remove)
                    Button(dismissing: "Cancel", role: .cancel)
                } message: {
                    Text("This will remove the step and its connections from the draft.")
                }
        }.onChange(of: node, initial: true) { _, value in raw = formattedJSON(.object(value)) }
    }

    private var functionChoices: [WorkflowChoice] {
        functions.map { .init(id: $0.name, label: $0.name, detail: $0.description) }
    }

    @ViewBuilder private var agentTools: some View {
        let values = node["tools"]?.arrayValue ?? []
        DisclosureGroup("Allowed tools (\(values.count))") {
            ForEach(values.indices, id: \.self) { index in
                if let name = values[index].stringValue {
                    HStack {
                        Text(name)
                        Spacer()
                        Button("Remove", role: .destructive) {
                            var edited = values
                            edited.remove(at: index)
                            update("tools", .array(edited))
                        }.accessibilityLabel("Remove " + name)
                    }
                }
            }
            WorkflowResourcePicker(title: "Add tool", selection: "",
                catalog: .available(functionChoices.filter { !values.contains(.string($0.id)) })) { item in
                if let item { update("tools", .array(values + [.string(item.id)])) }
            }.disabled(values.count >= 128)
        }
    }

    @ViewBuilder private var accountField: some View {
        let provider = selectedFunction?.accountSource
        let slots = resources.keys.sorted().compactMap { key -> WorkflowChoice? in
            guard resources[key]?.objectValue?["kind"] == .string("account") else { return nil }
            return .init(id: "slot:" + key, label: "Slot · " + key)
        }
        if provider == "manual" {
            TextField("Registered account ID", text: Binding(
                get: { node["accountSlot"]?.stringValue ?? "" },
                set: { value in
                    var next = node
                    next["accountSlot"] = value.isEmpty ? nil : .string(value)
                    node = next
                }))
                .textInputAutocapitalization(.never)
            if !slots.isEmpty {
                WorkflowResourcePicker(title: "Account slot", selection: node["accountSlot"]?.stringValue ?? "",
                    catalog: .available(slots), clearLabel: "Default account") { setOptional("accountSlot", $0) }
            }
        } else {
            WorkflowRemotePicker(title: "Account", selection: node["accountSlot"]?.stringValue ?? "",
            scope: provider ?? "", clearLabel: "Default account", load: {
                guard let provider else { return slots }
                let accounts = try await service.availableAccounts(provider: provider)
                return slots + accounts.map { .init(id: $0.id, label: $0.label, detail: $0.id) }
            }
            ) { setOptional("accountSlot", $0) }
        }
    }

    private func setOptional(_ name: String, _ item: WorkflowChoice?) {
        var next = node
        next[name] = item.map { .string($0.id) }
        node = next
    }
}

/// A team is bound to an exact revision. Updating the shared preset must never
/// silently change the behavior of an already published workflow.
struct WorkflowTeamPicker: View {
    @Binding var node: [String: JSONValue]
    let service: WorkflowsService
    let projectId: String?
    var title: String?
    @State private var teams: [AgentTeamPreset]?
    @State private var expanded = false
    @State private var failed = false
    @State private var loading = false

    private var selected: String? { node["teamId"]?.stringValue }
    private var revision: Int? {
        if case .number(let value) = node["teamRevision"] { return Int(exactly: value) }
        return nil
    }

    var body: some View {
        DisclosureGroup("\(title ?? "Agent team") · \(selectionLabel)", isExpanded: $expanded) {
            if loading {
                ProgressView("Loading teams…")
            } else if let teams {
                if teams.isEmpty {
                    Text("No compatible teams available for this workflow.").foregroundStyle(.secondary)
                }
                ForEach(teams) { team in
                    Button {
                        update(team)
                    } label: {
                        let pinned = selected == team.id && revision == team.revision
                        VStack(alignment: .leading, spacing: 4) {
                            Label("\(team.name) · v\(team.revision)", systemImage: pinned ? "checkmark.circle.fill" : "circle")
                            let scope = team.projectId == nil ? "Global" : "This project"
                            Text("\(scope) · \(TeamStrategyPicker.title(team.strategy ?? "lead"))")
                                .font(.footnote).foregroundStyle(Color.secondary)
                            if team.shareKnowledge == true && team.projectId != nil {
                                Label("Reuses project knowledge", systemImage: "books.vertical")
                                    .font(.footnote).foregroundStyle(Color.secondary)
                            }
                            if team.strategy == "supervised" {
                                Text("Requires manual assignment and review.").font(.footnote).foregroundStyle(Color.secondary)
                            }
                        }
                        .frame(minHeight: 44, alignment: .leading)
                    }.buttonStyle(.borderless)
                }
                if let selected, !teams.contains(where: { $0.id == selected && $0.revision == revision }) {
                    Label("The saved revision is unavailable. Select the current team or clear this selection before publishing.",
                          systemImage: "exclamationmark.triangle")
                }
            } else if failed {
                Button("Retry loading teams") { Task { await load() } }
            }
            if selected != nil { Button("Clear selection") { update(nil) } }
            Text("The step runs with the selected revision. If the team changes, review it and publish an updated workflow.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .task(id: expanded ? projectId ?? "" : nil) {
            if expanded { await load() }
        }
    }

    private var selectionLabel: String {
        guard let selected else { return title == nil ? "Off" : "Choose a team" }
        let name = teams?.first(where: { $0.id == selected })?.name ?? "Saved team"
        return name + (revision.map { " · v\($0)" } ?? "")
    }

    private func update(_ team: AgentTeamPreset?) {
        var next = node
        next["teamId"] = team.map { .string($0.id) }
        next["teamRevision"] = team.map { .number(Double($0.revision)) }
        node = next
    }

    private func load() async {
        teams = nil
        loading = true
        failed = false
        defer { loading = false }
        do {
            let result = try await service.availableTeams(projectId: projectId)
            if !Task.isCancelled { teams = result }
        } catch { if !Task.isCancelled { failed = true } }
    }
}

private struct WorkflowWatcherLinks: View {
    let execution: GaiaWorkflowExecution
    let binding: GaiaWorkflowExecution.BindingOrigin
    let service: WorkflowsService
    @State private var scopedBindings: [GaiaWorkflowBinding] = []
    @State private var lookupFailed = false
    @State private var attempt = 0

    var body: some View {
        DisclosureGroup("Trigger evidence") {
            LabeledContent("Binding", value: binding.id)
            LabeledContent("Generation", value: String(binding.generation))
            LabeledContent("Source", value: binding.sourceId)
            LabeledContent("Source event", value: binding.eventId)
        }
        .task(id: "\(execution.id)/\(attempt)") {
            scopedBindings = []
            lookupFailed = false
            guard binding.watcherCheckId == nil else { return }
            do {
                let rows = try await service.bindings(execution.workflowId)
                try Task.checkCancellation()
                scopedBindings = rows
            } catch {
                if !Task.isCancelled { lookupFailed = true }
            }
        }
        switch binding.watcherOrigin(bindings: scopedBindings) {
        case .check(let watcherId, let checkId):
            NavigationLink("Open originating Watcher check", value: GaiaTabShellView.MoreRoute.watcherCheck(id: watcherId, checkId: checkId))
        case .history(let watcherId):
            Text("This older per-item execution did not retain the individual check.").font(.footnote)
            NavigationLink("Open Watcher history", value: GaiaTabShellView.MoreRoute.watchers(id: watcherId))
        case nil:
            if lookupFailed { Button("Retry trigger details") { attempt += 1 } }
        }
    }
}

private struct WorkflowRunView: View {
    let navigate: (AppRouter.WorkflowDestination) -> Void
    let service: WorkflowsService
    let id: String
    @State private var execution: GaiaWorkflowExecution?
    @State private var version: GaiaWorkflowVersion?
    @State private var steps: [GaiaWorkflowStep] = []
    @State private var history: [GaiaWorkflowEvent] = []
    @State private var children: [GaiaWorkflowExecution] = []
    @State private var childCursor: String?
    @State private var childPageCount = 1
    @State private var approval: GaiaWorkflowToolApproval?
    @State private var receipt: GaiaWorkflowToolApproval?
    @State private var confirmCancel = false
    @State private var confirmRerun = false
    @State private var repeatOccurrence: GaiaWorkflowStep?
    @State private var evidence = ""
    @State private var refreshError: String?
    @State private var refreshGeneration = 0
    @StateObject private var action = WorkflowAction()
    @EnvironmentObject private var router: AppRouter
    private let terminal = ["completed", "failed", "cancelled"]

    private func stepLabel(_ step: GaiaWorkflowStep) -> String {
        let nodes = version?.definition["nodes"]?.arrayValue?.compactMap(\.objectValue) ?? []
        guard let node = nodes.first(where: { $0.selfIdentifier == step.nodeId }) else { return step.kind.capitalized }
        if let label = node.workflowLabel { return label }
        if let function = node["function"]?.objectValue?["name"]?.stringValue { return function }
        return node["action"]?.stringValue ?? step.kind.capitalized
    }

    private func eventLabel(_ type: String) -> String {
        let labels = [
            "execution.admitted": "Execution queued", "execution.completed": "Execution completed",
            "execution.cancelled": "Execution cancelled", "execution.failed": "Execution failed",
            "step.advance": "Step completed",
            "step.dispatched": "Action dispatched", "step.wait": "Waiting for a result",
            "step.retry_scheduled": "Retry scheduled",
            "step.needs_attention": "Step needs attention", "execution.runtime_attention": "Runtime needs attention",
        ]
        return labels[type]
            ?? type.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ").capitalized
    }

    var body: some View {
        List {
            WorkflowFeedback(action: action)
            if let refreshError {
                Text(refreshError).foregroundStyle(.red)
                Button("Retry loading execution details") { Task { _ = await refreshSnapshot() } }
            }
            if let execution {
                Section("Execution") {
                    LabeledContent(
                        "Status", value: execution.status.replacingOccurrences(of: "_", with: " ").capitalized)
                    LabeledContent("Version", value: String(execution.version))
                    LabeledContent("Runtime", value: execution.runtimeProfile)
                    if let parent = execution.parentExecutionId {
                        NavigationLink("Open parent execution", value: GaiaTabShellView.MoreRoute.workflows(.execution(parent)))
                    }
                    if let original = execution.rerunOfExecutionId {
                        NavigationLink("Open original execution", value: GaiaTabShellView.MoreRoute.workflows(.execution(original)))
                    }
                    if let reason = execution.reason { Text(reason) }
                    if let binding = execution.binding {
                        WorkflowWatcherLinks(execution: execution, binding: binding, service: service)
                    }
                    if !terminal.contains(execution.status) {
                        Button("Cancel execution", role: .destructive) { confirmCancel = true }.disabled(action.busy)
                    } else {
                        Button("Run this version again") { confirmRerun = true }.disabled(action.busy)
                    }
                }
                if let approval, approval.status == "pending" {
                    Section("Approve " + approval.name) {
                        if let target = approval.target {
                            LabeledContent("Registration", value: target["registrationId"]?.stringValue ?? "")
                            if let account = target["accountId"]?.stringValue { LabeledContent("Account", value: account) }
                            if let device = target["deviceId"]?.stringValue { LabeledContent("Device", value: device) }
                        }
                        if let expires = approval.expiresAt { LabeledContent("Expires", value: expires) }
                        Text(formattedJSON(approval.argumentsPreview)).font(.body.monospaced()).textSelection(.enabled)
                        ForEach(["approve", "reject"], id: \.self) { decision in
                            Button(decision.capitalized) {
                                action.run(approval.id + decision) { key in
                                    _ = try await service.decideTool(
                                        approval, decision: decision == "approve" ? .approve : .reject, key: key)
                                    try await refresh()
                                }
                            }.disabled(action.busy)
                        }
                    }
                }
                Section("Steps") {
                    ForEach(steps) { step in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(stepLabel(step)).font(.headline)
                            if let previous = step.supersedesOccurrenceId {
                                LabeledContent("Repeats occurrence", value: previous)
                            }
                            if let successor = step.supersededByOccurrenceId {
                                LabeledContent("Repeated by", value: successor)
                            }
                            if let input = step.mappedInput {
                                DisclosureGroup("Mapped input") {
                                    Text(formattedJSON(input)).font(.caption.monospaced()).textSelection(.enabled)
                                }
                            }
                            if ["tool", "device"].contains(step.kind),
                                step.effectPhase != "unstarted" || step.reference != nil
                            {
                                Button("Operation receipt") {
                                    action.run("receipt-" + step.id) { _ in
                                        receipt = try await service.toolApproval(step.operationId)
                                    }
                                }
                            }
                            Text(step.status.replacingOccurrences(of: "_", with: " ").capitalized).font(.caption)
                                .foregroundStyle(.secondary)
                            if ["tool", "agent", "device", "notification"].contains(step.kind), step.attempts > 0 {
                                Text("\(step.attempts) " + (step.attempts == 1 ? "attempt" : "attempts")).font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if step.status == "waiting" && step.kind == "decision" {
                                Text(
                                    version?.definition["nodes"]?.arrayValue?.compactMap(\.objectValue).first {
                                        $0.selfIdentifier == step.nodeId
                                    }?["prompt"]?.stringValue ?? "Decision required")
                                HStack {
                                    decisionButton("Approve", .approve, step)
                                    decisionButton("Reject", .reject, step)
                                }
                            }
                            if step.status == "needs_attention" {
                                TextField("Evidence for resolution", text: $evidence)
                                Button("Repeat operation", role: .destructive) { repeatOccurrence = step }
                                    .disabled(
                                        evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || action.busy)
                                ForEach([true, false], id: \.self) { completed in
                                    Button(completed ? "Record verified completion" : "Record verified failure") {
                                        action.run(step.id + evidence + String(completed)) { key in
                                            _ = try await service.resolve(
                                                id, stepId: step.id, completed: completed, evidence: evidence, key: key)
                                            try await refresh()
                                        }
                                    }.disabled(
                                        evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || action.busy)
                                }
                            }
                            if step.kind == "agent", let data = step.output?.objectValue,
                                let chat = data["conversationId"]?.stringValue
                            {
                                Button("Open agent run") {
                                    router.openConversation(
                                        .init(id: chat, runId: data["runId"]?.stringValue, approvalRequestId: nil))
                                }
                            } else if step.kind == "agent", let runId = step.reference {
                                Button("Open agent run") {
                                    action.run(runId) { _ in
                                        try await service.agentRun(runId)
                                    } present: { run in
                                        router.openConversation(
                                            .init(id: run.conversationId, runId: run.id, approvalRequestId: nil))
                                    }
                                }
                            }
                            if let result = step.output, result != .null {
                                DisclosureGroup("Result") {
                                    Text(formattedJSON(result)).font(.caption.monospaced()).textSelection(.enabled)
                                }
                            }
                        }
                        // Several actions share a List row. Each tap must target only its own button.
                        .buttonStyle(.borderless)
                    }
                }
                if !children.isEmpty {
                    Section("Child executions") {
                        ForEach(children) { child in
                            NavigationLink(value: GaiaTabShellView.MoreRoute.workflows(.execution(child.id))) {
                                VStack(alignment: .leading) {
                                    Text(child.status.capitalized)
                                    Text(child.createdAt).font(.caption)
                                }
                            }
                        }
                        if childCursor != nil {
                            Button("Load more child executions") {
                                childCursor = nil
                                childPageCount += 1
                            }
                        }
                    }
                }
                Section("Timeline") {
                    if let pruned = execution.historyPrunedAt {
                        Text("Earlier history expired on " + pruned).foregroundStyle(.secondary)
                    }
                    ForEach(history) { event in
                        DisclosureGroup(eventLabel(event.type)) {
                            Text(event.createdAt).font(.caption)
                            if let data = event.payload {
                                Text(formattedJSON(data)).font(.caption.monospaced()).textSelection(.enabled)
                            }
                        }
                    }
                }
                Section("Input and output") {
                    DisclosureGroup("Input") { Text(formattedJSON(execution.input)).textSelection(.enabled) }
                    if let output = execution.output {
                        DisclosureGroup("Output") { Text(formattedJSON(output)).textSelection(.enabled) }
                    }
                }
            } else if action.error == nil && refreshError == nil {
                ProgressView("Loading execution")
            }
        }
        .onDisappear { action.leaveScreen() }
        .navigationTitle("Execution")
        .task(id: childPageCount) {
            while !Task.isCancelled {
                guard await refreshSnapshot() else { break }
                if let execution, terminal.contains(execution.status),
                    children.allSatisfy({ terminal.contains($0.status) }),
                    max(history.last?.sequence ?? 0, (execution.firstAvailableSequence ?? 1) - 1) >= execution.sequence
                {
                    break
                }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
        .refreshable { _ = await refreshSnapshot() }
        .alert("Run this version again?", isPresented: $confirmRerun) {
            Button("Run again") {
                action.run("rerun-" + id) { key in
                    try await service.rerun(id, key: key).id
                } present: { navigate(.execution($0)) }
            }
            Button(dismissing: "Cancel", role: .cancel)
        } message: {
            Text("Start a new execution using the original version, input and runtime.")
        }
        .alert(
            "Repeat this operation?",
            isPresented: Binding(get: { repeatOccurrence != nil }, set: { if !$0 { repeatOccurrence = nil } }),
            presenting: repeatOccurrence
        ) { step in
            Button("Accept duplicate risk and repeat", role: .destructive) {
                action.run("repeat-" + step.id + evidence) { key in
                    _ = try await service.repeatStep(id, stepId: step.id, evidence: evidence, key: key)
                    evidence = ""
                    try await refresh()
                }
            }
            Button(dismissing: "Cancel", role: .cancel)
        } message: { _ in
            Text("The previous action may have already taken effect. Repeating it can create a duplicate.")
        }
        .sheet(item: $receipt) { item in
            NavigationStack {
                List {
                    LabeledContent("Function", value: item.name)
                    LabeledContent("Operation status", value: item.status)
                    LabeledContent("Operation ID", value: item.id)
                    LabeledContent("Request hash", value: item.requestHash)
                    if let receiptId = item.decisionReceiptId { LabeledContent("Decision receipt", value: receiptId) }
                    if let expires = item.expiresAt { LabeledContent("Expires", value: expires) }
                    if let target = item.target {
                        Section("Reviewed target") { Text(formattedJSON(.object(target))).font(.body.monospaced()) }
                    }
                    Section("Reviewed arguments") {
                        Text(formattedJSON(item.argumentsPreview)).font(.body.monospaced())
                    }
                }.textSelection(.enabled).navigationTitle("Operation receipt").toolbar {
                    Button("Done") { receipt = nil }
                }
            }
        }
        .confirmationDialog("Cancel this execution?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Cancel execution", role: .destructive) {
                action.run("cancel") { key in
                    _ = try await service.cancel(id, key: key)
                    try await refresh()
                }
            }
            Button(dismissing: "Keep running", role: .cancel)
        }
    }

    private func decisionButton(_ label: String, _ choice: WorkflowsService.Decision, _ step: GaiaWorkflowStep)
        -> some View
    {
        Button(label) {
            action.run(step.id + choice.rawValue) { key in
                _ = try await service.decide(id, stepId: step.id, decision: choice, key: key)
                try await refresh()
            }
        }.buttonStyle(.bordered).disabled(action.busy)
    }

    private func responseStatus(_ error: Error) -> Int? {
        guard let error = error as? NetworkError else { return nil }
        switch error {
        case .httpError(let status, _), .apiError(let status, _, _): return status
        default: return nil
        }
    }

    private func refreshSnapshot() async -> Bool {
        do {
            try await refresh()
            return true
        } catch {
            guard !Task.isCancelled else { return false }
            refreshError = error.localizedDescription
            if let status = responseStatus(error) {
                if [401, 403, 404].contains(status) {
                    execution = nil
                    version = nil
                    steps = []
                    history = []
                    children = []
                    childCursor = nil
                    receipt = nil
                    approval = nil
                    evidence = ""
                }
                return status == 429 || status >= 500
            }
            return error is URLError
        }
    }

    private func refresh() async throws {
        refreshGeneration += 1
        let generation = refreshGeneration
        do {
            try await loadSnapshot(generation: generation)
        } catch {
            guard generation == refreshGeneration else { return }
            throw error
        }
    }

    private func loadSnapshot(generation: Int) async throws {
        async let header = service.getExecution(id)
        async let occurrences = service.steps(id)
        let (snapshot, nodes) = try await (header, occurrences)
        var record = snapshot
        let events: GaiaWorkflowEvents
        do {
            events = try await service.events(
                id, after: max((record.firstAvailableSequence ?? 1) - 1, history.last?.sequence ?? 0))
        } catch {
            guard responseStatus(error) == 410 else { throw error }
            record = try await service.getExecution(id)
            events = try await service.events(id, after: (record.firstAvailableSequence ?? 1) - 1)
        }

        let details = try await WorkflowExecutionDetails.load(service: service, execution: record, steps: nodes, cachedVersion: version, childPageCount: childPageCount)
        try Task.checkCancellation()
        guard generation == refreshGeneration else { return }
        let first = record.firstAvailableSequence ?? 1
        refreshError = details.errors.isEmpty ? nil : details.errors.joined(separator: "\n")
        execution = record
        version = details.version
        approval = details.approval
        steps = nodes
        if record.historyPrunedAt != nil { history.removeAll { $0.sequence < first } }
        children = details.children?.executions ?? []
        childCursor = details.children?.nextCursor

        let last = history.last?.sequence ?? 0
        history.append(contentsOf: events.events.filter { $0.sequence > last })
    }
}

struct WorkflowExecutionDetails {
    let version: GaiaWorkflowVersion?
    let approval: GaiaWorkflowToolApproval?
    let children: GaiaWorkflowExecutionPage?
    let errors: [String]

    static func load(service: WorkflowsService, execution: GaiaWorkflowExecution, steps: [GaiaWorkflowStep],
                     cachedVersion: GaiaWorkflowVersion?, childPageCount: Int = 1) async throws -> Self {
        var errors: [String] = []
        func read<Value>(_ description: String, _ request: () async throws -> Value) async throws -> Value? {
            do { return try await request() }
            catch is CancellationError { throw CancellationError() }
            catch {
                try Task.checkCancellation()
                errors.append(description + " " + error.localizedDescription)
                return nil
            }
        }

        var version = cachedVersion
        if version == nil {
            version = try await read("Couldn’t load the published version.") {
                try await service.version(execution.workflowId, version: execution.version)
            }
        }
        var approval: GaiaWorkflowToolApproval?
        if let waiting = steps.first(where: { ($0.kind == "tool" || $0.kind == "device") && $0.status == "waiting" }) {
            approval = try await read("Couldn’t load the pending approval.") {
                try await service.toolApproval(waiting.operationId)
            }
        }
        var children: GaiaWorkflowExecutionPage?
        if steps.contains(where: { ["subworkflow", "parallel", "forEach"].contains($0.kind) }) {
            children = try await read("Couldn’t load child executions.") {
                try await service.childExecutions(parentExecutionId: execution.id, pageCount: childPageCount)
            }
        }
        return Self(version: version, approval: approval, children: children, errors: errors)
    }
}
