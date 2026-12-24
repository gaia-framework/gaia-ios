import GaiaSDK
import SwiftUI

struct WorkflowChoice: Identifiable {
    let id: String
    let label: String
    var detail: String? = nil
    var latestVersion: Int? = nil
    var advertised: [String] = []

    static func device(_ device: ConnectedDevice, event: Bool) -> Self {
        let items = event ? CapabilityDisplayItem.eventItems(for: device) : CapabilityDisplayItem.actionItems(for: device)
        return .init(id: device.id, label: device.fleetName, detail: device.id, advertised: items.map(\.identifier).sorted())
    }
}

enum WorkflowCatalog {
    case loading
    case available([WorkflowChoice])
    case failed(String)

    func map(_ transform: ([WorkflowChoice]) -> [WorkflowChoice]) -> WorkflowCatalog {
        if case .available(let rows) = self { return .available(transform(rows)) }
        return self
    }
}

/// Each response belongs to the source that issued it (a project, installation, device, or child).
struct WorkflowCatalogSource<Content: View>: View {
    let scope: String
    let load: () async throws -> [WorkflowChoice]
    @ViewBuilder let content: (WorkflowCatalog, @escaping () -> Void) -> Content

    @State private var phase = WorkflowCatalog.loading
    @State private var loadedScope: String?
    @State private var attempt = 0

    var body: some View {
        content(loadedScope == scope ? phase : .loading) {
            phase = .loading
            attempt += 1
        }
        .task(id: [scope, String(attempt)]) {
            phase = .loading
            loadedScope = scope
            do {
                let result = try await load()
                try Task.checkCancellation()
                var ids: Set<String> = []
                phase = .available(result.filter { ids.insert($0.id).inserted })
            } catch {
                if !Task.isCancelled { phase = .failed(error.localizedDescription) }
            }
        }
    }
}

struct WorkflowResourcePicker: View {
    let title: String
    let selection: String
    let catalog: WorkflowCatalog
    var placeholder = "Choose…"
    var empty = "No available choices"
    var clearLabel: String? = nil
    var retry: (() -> Void)? = nil
    let choose: (WorkflowChoice?) -> Void

    @State private var presented = false
    @State private var search = ""

    private var choices: [WorkflowChoice] {
        if case .available(let rows) = catalog { return rows }
        return []
    }

    private var selected: String {
        if selection.isEmpty { return clearLabel ?? placeholder }
        if case .loading = catalog { return "Loading selection…" }
        if let item = choices.first(where: { $0.id == selection }) { return item.label }
        if case .available = catalog { return "Unavailable · " + selection }
        return selection
    }

    var body: some View {
        Button {
            search = ""
            presented = true
        } label: {
            LabeledContent(title) {
                HStack(spacing: 6) {
                    if case .loading = catalog { ProgressView().controlSize(.small) }
                    if case .failed = catalog { Image(systemName: "exclamationmark.circle") }
                    Text(selected).multilineTextAlignment(.trailing)
                    Image(systemName: "chevron.up.chevron.down").font(.caption)
                }
            }
        }
        .foregroundStyle(.primary)
        .accessibilityLabel(title)
        .accessibilityValue(selected)
        .accessibilityIdentifier("workflow-picker-" + title)
        .sheet(isPresented: $presented) {
            NavigationStack {
                List {
                    if let clearLabel { Button(clearLabel) { commit(nil) } }
                    switch catalog {
                    case .loading: ProgressView("Loading choices")
                    case .failed(let reason):
                        Text(reason).foregroundStyle(.secondary)
                        if let retry { Button("Try again", action: retry) }
                    case .available:
                        if !selection.isEmpty && !choices.contains(where: { $0.id == selection }) {
                            LabeledContent("Saved selection", value: selection)
                                .accessibilityHint("This value is unavailable. Closing preserves it.")
                        }
                        let rows = choices.filter { item in
                            search.isEmpty || [item.label, item.id, item.detail ?? ""].contains {
                                $0.localizedCaseInsensitiveContains(search)
                            }
                        }
                        if rows.isEmpty {
                            Text(search.isEmpty ? empty : "No matching choices").foregroundStyle(.secondary)
                        }
                        ForEach(rows) { item in
                            Button { commit(item) } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(item.label)
                                        if let detail = item.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                                    }
                                    Spacer()
                                    if item.id == selection { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    }
                }
                .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { presented = false } }
                    if let retry, case .available = catalog {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Refresh choices", systemImage: "arrow.clockwise", action: retry)
                        }
                    }
                }
            }
        }
    }

    private func commit(_ item: WorkflowChoice?) {
        choose(item)
        presented = false
    }
}

struct WorkflowRemotePicker: View {
    let title: String
    let selection: String
    let scope: String
    var clearLabel: String? = nil
    let load: () async throws -> [WorkflowChoice]
    let choose: (WorkflowChoice?) -> Void

    var body: some View {
        WorkflowCatalogSource(scope: scope, load: load) { items, retry in
            WorkflowResourcePicker(title: title, selection: selection, catalog: items,
                clearLabel: clearLabel, retry: retry, choose: choose)
        }
    }
}

struct WorkflowDevicePicker: View {
    let service: WorkflowsService
    let selection: String
    let slots: [String: JSONValue]
    let event: Bool
    let command: String
    let selectDevice: (String) -> Void
    let selectCommand: (String) -> Void

    var body: some View {
        WorkflowCatalogSource(scope: "trusted-devices", load: {
            try await service.availableDevices().map { WorkflowChoice.device($0, event: event) }
        }) { devices, retry in
            let slotChoices = slots.keys.sorted().compactMap { id -> WorkflowChoice? in
                guard slots[id]?.objectValue?["kind"] == .string("device") else { return nil }
                return .init(id: "slot:" + id, label: "Slot · " + id)
            }
            WorkflowResourcePicker(title: "Device", selection: selection, catalog: devices.map { $0 + slotChoices },
                empty: "No trusted devices", retry: retry) { item in
                if let item, item.id != selection { selectDevice(item.id) }
            }
            if !selection.isEmpty {
                let resolved = selection.hasPrefix("slot:")
                    ? slots[String(selection.dropFirst(5))]?.objectValue?["resourceId"]?.stringValue : selection
                WorkflowResourcePicker(title: event ? "Advertised event" : "Action", selection: command,
                    catalog: devices.map { all in
                        (all.first { $0.id == resolved }?.advertised ?? []).map { .init(id: $0, label: $0) }
                    }, retry: retry) { item in if let item { selectCommand(item.id) } }
            }
        }
    }
}

struct WorkflowChildSettings: View {
    let node: [String: JSONValue]
    let parentId: String
    let projectId: String?
    let service: WorkflowsService
    let inputSchema: JSONValue?
    let prior: [String: JSONValue]
    let save: ([String: JSONValue]) -> Void

    private var branches: [JSONValue] { node["branches"]?.arrayValue ?? [] }

    var body: some View {
        WorkflowCatalogSource(scope: parentId + "/" + (projectId ?? ""), load: {
            try await service.publishedChildren(parentId: parentId, projectId: projectId).map {
                WorkflowChoice(id: $0.id, label: $0.name, detail: $0.id, latestVersion: $0.latestVersion)
            }
        }) { catalog, retry in
            if node["kind"] == .string("parallel") {
                branchSettings(catalog, retry: retry)
            } else {
                targetFields(node, catalog, retry: retry, change: save)
            }
        }
        if node["kind"] != .string("subworkflow") {
            Stepper("Concurrent children · \(concurrency)", value: Binding(
                get: { concurrency }, set: { replace("maxConcurrency", .number(Double($0))) }), in: 1...8)
        }
    }

    private var concurrency: Int {
        if case let .number(number)? = node["maxConcurrency"], (1...8).contains(number) { return Int(number) }
        return 1
    }

    @ViewBuilder private func branchSettings(_ catalog: WorkflowCatalog, retry: @escaping () -> Void) -> some View {
        Picker("Finish when", selection: Binding(
            get: { node["join"]?.stringValue ?? "" }, set: { replace("join", .string($0)) })) {
            Text("All branches complete").tag("all")
            Text("Any branch completes").tag("any")
        }
        ForEach(branches.indices, id: \.self) { index in
            if let branch = branches[index].objectValue {
                DisclosureGroup(branchTitle(branch, index: index, catalog: catalog)) {
                    targetFields(branch, catalog, retry: retry) { updated in replaceBranch(index, with: updated) }
                    DisclosureGroup("Branch input") {
                        WorkflowValueMapping(schema: nil, inputSchema: inputSchema, prior: prior,
                            value: branch["input"] ?? .object(["from": .string("input")])) { expression in
                            var updated = branch
                            updated["input"] = expression
                            replaceBranch(index, with: updated)
                        }
                    }
                    Button("Remove branch", role: .destructive) {
                        var updated = branches
                        updated.remove(at: index)
                        replace("branches", .array(updated))
                    }
                }
            }
        }
        Button("Add branch") {
            let branch: JSONValue = .object([
                "id": .string("branch-" + UUID().uuidString), "workflowId": .string(""),
                "input": .object(["from": .string("input")])
            ])
            replace("branches", .array(branches + [branch]))
        }.disabled(branches.count >= 32)
    }

    private func branchTitle(_ branch: [String: JSONValue], index: Int, catalog: WorkflowCatalog) -> String {
        let prefix = "Branch \(index + 1)"
        guard case .available(let choices) = catalog,
            let child = choices.first(where: { $0.id == branch["workflowId"]?.stringValue }) else { return prefix }
        return prefix + " · " + child.label
    }

    @ViewBuilder private func targetFields(
        _ target: [String: JSONValue], _ catalog: WorkflowCatalog,
        retry: @escaping () -> Void, change: @escaping ([String: JSONValue]) -> Void
    ) -> some View {
        let id = target["workflowId"]?.stringValue ?? ""
        WorkflowResourcePicker(title: "Child workflow", selection: id, catalog: catalog,
            empty: "No other published workflows in this project", retry: retry) { choice in
            guard let choice, let latest = choice.latestVersion, choice.id != id else { return }
            var updated = target
            updated["workflowId"] = .string(choice.id)
            updated["version"] = .number(Double(latest))
            change(updated)
        }
        if !id.isEmpty {
            let version = target["version"].flatMap { value -> String? in
                guard case let .number(n) = value, let exact = Int(exactly: n) else { return nil }
                return String(exact)
            } ?? ""
            if case .available(let choices) = catalog, choices.contains(where: { $0.id == id }) {
                WorkflowCatalogSource(scope: id, load: {
                    try await service.versions(id).sorted { $0.version > $1.version }.map {
                        WorkflowChoice(id: String($0.version), label: "Version \($0.version)", detail: $0.createdAt)
                    }
                }) { versions, retryVersions in
                    WorkflowResourcePicker(title: "Pinned version", selection: version, catalog: versions,
                        empty: "No published versions", retry: retryVersions) { choice in
                        guard let choice, let value = Int(choice.id) else { return }
                        var updated = target
                        updated["version"] = .number(Double(value))
                        change(updated)
                    }
                }
            } else if !version.isEmpty {
                LabeledContent("Pinned version", value: version)
            }
        }
    }

    private func replace(_ field: String, _ value: JSONValue) {
        var updated = node
        updated[field] = value
        save(updated)
    }

    private func replaceBranch(_ index: Int, with branch: [String: JSONValue]) {
        var updated = branches
        updated[index] = .object(branch)
        replace("branches", .array(updated))
    }
}

extension GaiaWorkflowTemplate {
    /// An imported team and its revision must belong to the same node.
    func teamRevisionSlot(for team: Slot) -> Slot? {
        guard team.path.count == 3, team.path.first == "nodes", team.path.last == "teamId", team.type == "string" else { return nil }
        let path = Array(team.path.dropLast()) + ["teamRevision"]
        return slots.first { $0.path == path && $0.type == "number" }
    }

    var validTeamSlots: Bool {
        let teams = slots.filter { $0.path.count == 3 && $0.path.first == "nodes" && $0.path.last == "teamId" }
        let revisions = slots.filter { $0.path.count == 3 && $0.path.first == "nodes" && $0.path.last == "teamRevision" }
        let paired = teams.compactMap(teamRevisionSlot)
        return Set(slots.map(\.id)).count == slots.count && paired.count == teams.count
            && paired.count == revisions.count && Set(paired.map(\.id)).count == paired.count
    }

    func clearProjectBindings(_ values: inout [String: String]) {
        for slot in slots {
            let path = Array(slot.path.dropFirst(2))
            if ["workflowId", "version", "accountSlot"].contains(path.last ?? "") ||
                path == ["teamId"] || path == ["teamRevision"] || path == ["function", "name"] || path.first == "tools" {
                values.removeValue(forKey: slot.id)
            }
        }
    }
}

struct WorkflowTemplateBindingFields: View {
    let service: WorkflowsService
    let template: GaiaWorkflowTemplate
    let projectId: String?
    @Binding var values: [String: String]

    var body: some View {
        ForEach(template.slots) { slot in
            let path = Array(slot.path.dropFirst(2))
            if let revision = template.teamRevisionSlot(for: slot) {
                WorkflowTeamPicker(node: teamBinding(slot, revision), service: service, projectId: projectId, title: slot.label)
                    .id([slot.id, projectId ?? ""])
            } else if path == ["teamRevision"] && sibling(slot, "teamId") != nil {
                EmptyView()
            } else if path.last == "workflowId", let version = sibling(slot, "version") {
                DisclosureGroup(slot.label) {
                    WorkflowChildSettings(node: [
                        "kind": .string("subworkflow"), "workflowId": .string(values[slot.id] ?? ""),
                        "version": values[version.id].flatMap(Double.init).map(JSONValue.number) ?? .null
                    ], parentId: "", projectId: projectId, service: service, inputSchema: nil, prior: [:]) { updated in
                        values[slot.id] = updated["workflowId"]?.stringValue
                        if case let .number(n)? = updated["version"], let v = Int(exactly: n) {
                            values[version.id] = String(v)
                        }
                    }
                }
            } else if path == ["deviceId"], let action = sibling(slot, "action") {
                DisclosureGroup(slot.label) {
                    WorkflowDevicePicker(service: service, selection: values[slot.id] ?? "", slots: [:],
                        event: false, command: values[action.id] ?? "", selectDevice: { device in
                            values[slot.id] = device
                            values.removeValue(forKey: action.id)
                        }, selectCommand: { values[action.id] = $0 })
                }
            } else if (path.last == "version" && sibling(slot, "workflowId") != nil)
                || (path == ["action"] && sibling(slot, "deviceId") != nil) {
                EmptyView()
            } else if path == ["model"] || path == ["assistantId"] || path == ["function", "name"] || path.first == "tools" {
                WorkflowRemotePicker(title: slot.label, selection: values[slot.id] ?? "", scope: projectId ?? "",
                    load: { try await choices(path, slot: slot) }) { item in
                    if let item, item.id != values[slot.id] {
                        values[slot.id] = item.id
                        if path == ["function", "name"], let account = recordSlot(slot, ["accountSlot"]) {
                            values.removeValue(forKey: account.id)
                        }
                    }
                }
            } else if path == ["accountSlot"], let function = recordSlot(slot, ["function", "name"]) {
                WorkflowTemplateAccountField(service: service, projectId: projectId, function: values[function.id] ?? "",
                    title: slot.label, selection: Binding(get: { values[slot.id] ?? "" }, set: { values[slot.id] = $0 }))
            } else {
                TextField(slot.label + (slot.type == "json" ? " (JSON)" : ""), text: Binding(
                    get: { values[slot.id] ?? "" }, set: { values[slot.id] = $0 }))
                    .textInputAutocapitalization(.never)
            }
        }
    }

    func teamBinding(_ team: GaiaWorkflowTemplate.Slot, _ revision: GaiaWorkflowTemplate.Slot) -> Binding<[String: JSONValue]> {
        Binding(get: {
            guard let id = values[team.id], let version = values[revision.id].flatMap(Int.init) else { return [:] }
            return ["teamId": .string(id), "teamRevision": .number(Double(version))]
        }, set: { node in
            var next = values
            next.removeValue(forKey: team.id)
            next.removeValue(forKey: revision.id)
            if let id = node["teamId"]?.stringValue, case .number(let n) = node["teamRevision"],
               let version = Int(exactly: n), version > 0 {
                next[team.id] = id
                next[revision.id] = String(version)
            }
            values = next
        })
    }

    private func choices(_ path: [String], slot: GaiaWorkflowTemplate.Slot) async throws -> [WorkflowChoice] {
        if path == ["model"] {
            return try await service.availableModels().map { .init(id: $0.id, label: $0.name, detail: $0.provider) }
        }
        if path == ["assistantId"] {
            return try await service.availableAssistants().map { .init(id: $0.id, label: $0.name, detail: $0.id) }
        }
        let needsAccount = path == ["function", "name"] && recordSlot(slot, ["accountSlot"]) != nil
        let capabilities = try await service.capabilities(projectId: projectId)
        return capabilities.functions.filter { !needsAccount || $0.accountSource?.isEmpty == false }
            .map { .init(id: $0.name, label: $0.name, detail: $0.description) }
    }

    private func recordSlot(_ slot: GaiaWorkflowTemplate.Slot, _ path: [String]) -> GaiaWorkflowTemplate.Slot? {
        template.slots.first { $0.path == Array(slot.path.prefix(2)) + path }
    }

    private func sibling(_ slot: GaiaWorkflowTemplate.Slot, _ field: String) -> GaiaWorkflowTemplate.Slot? {
        template.slots.first { $0.path == Array(slot.path.dropLast()) + [field] }
    }
}

private struct WorkflowTemplateAccountField: View {
    let service: WorkflowsService
    let projectId: String?
    let function: String
    let title: String
    @Binding var selection: String
    @State private var provider: String?
    @State private var error: String?
    @State private var loading = true
    @State private var attempt = 0

    var body: some View {
        Group {
            if function.isEmpty {
                LabeledContent(title, value: "Choose the function first")
            } else if loading {
                ProgressView("Loading account options")
            } else if let error {
                Text(error).foregroundStyle(.secondary)
                Button("Retry account options") { attempt += 1 }
            } else if provider == "manual" {
                TextField(title + " · Registered account ID", text: $selection).textInputAutocapitalization(.never)
            } else if let provider {
                WorkflowRemotePicker(title: title, selection: selection, scope: provider, load: {
                    try await service.availableAccounts(provider: provider).map {
                        .init(id: $0.id, label: $0.label, detail: $0.id)
                    }
                }) { item in if let item { selection = item.id } }
            } else {
                LabeledContent(title, value: "The selected function has no account resolver")
            }
        }
        .task(id: [projectId ?? "", function, String(attempt)]) {
            loading = true
            error = nil
            guard !function.isEmpty else { return }
            do {
                let capabilities = try await service.capabilities(projectId: projectId)
                try Task.checkCancellation()
                provider = capabilities.functions.first { $0.name == function }?.accountSource
                loading = false
            } catch {
                if !Task.isCancelled {
                    self.error = error.localizedDescription
                    loading = false
                }
            }
        }
    }
}
