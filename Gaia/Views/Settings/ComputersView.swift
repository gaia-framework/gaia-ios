import GaiaSDK
import SwiftUI

struct ComputersView: View {
    let services: ServiceBundle
    var chat: ChatViewModel?
    @Environment(\.dismiss) private var dismiss
    @State private var inventory: ComputerInventory?
    @State private var reloadID = UUID()
    @State private var error: String?
    @State private var busy = false
    @State private var deletions: [ComputersService.DeletedRecord] = []
    @State private var creating = false
    @State private var setupOffer: ComputerOffer?

    var body: some View {
        List {
            if let error {
                Section {
                    Text(error)
                    Button("Refresh Computers") { Task { await reload() } }
                }
            }
            if let inventory {
                if let chat { choices(inventory, chat: chat) } else { library(inventory) }
            } else if error == nil {
                ProgressView("Loading Computers…")
            }
        }
        .navigationTitle(chat == nil ? "Computers" : "Choose a Computer")
        .navigationBarTitleDisplayMode(chat == nil ? .automatic : .inline)
        .disabled(busy)
        .task(id: chat?.currentChatId) { await reload() }
        .refreshable { await reload() }
        .toolbar {
            ToolbarItem(placement: .secondaryAction) {
                Button("Refresh Computers", systemImage: "arrow.clockwise") { Task { await reload() } }
            }
            if chat != nil {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            } else if inventory != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button("New Computer", systemImage: "plus") { creating = true }.disabled(busy)
                }
            }
        }
        .sheet(isPresented: $creating) {
            NewComputerSheet(service: services.computers, profiles: inventory?.availableProfiles ?? []) {
                await reload()
            }
        }
    }

    @ViewBuilder private func choices(_ inventory: ComputerInventory, chat: ChatViewModel) -> some View {
        let selected = chat.computerId ?? inventory.conversationComputerId
        Section {
            Button { choose(nil) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Use default")
                        Text(inventory.computers.first { $0.id == inventory.defaultComputerId }?.name ?? (inventory.defaultComputerId == nil ? "Server default" : "Account default"))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if selected == nil { Image(systemName: "checkmark").foregroundStyle(Color.accentColor).accessibilityHidden(true) }
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected == nil ? .isSelected : [])
        } footer: { Text("This choice applies to this chat.") }
        let missingSelection = selected.map { id in !inventory.computers.contains { $0.id == id } } ?? false
        if !inventory.computers.isEmpty || missingSelection {
            Section("Computers") {
                if missingSelection {
                    LabeledContent(chat.computerName ?? "Selected Computer", value: "Unavailable")
                        .accessibilityAddTraits(.isSelected)
                }
                ForEach(inventory.computers) { computer in
                    Button { choose(computer.id) } label: {
                        HStack {
                            ComputerLabel(computer: computer)
                            Spacer()
                            if selected == computer.id { Image(systemName: "checkmark").foregroundStyle(Color.accentColor).accessibilityHidden(true) }
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!computer.selectable)
                    .accessibilityAddTraits(selected == computer.id ? .isSelected : [])
                }
            }
        }
    }

    @ViewBuilder private func library(_ inventory: ComputerInventory) -> some View {
        let offers = inventory.offers.filter { offer in !inventory.computers.contains { $0.defaultProfileId == offer.id } }
        if inventory.computers.isEmpty {
            ContentUnavailableView("No Computers yet", systemImage: "desktopcomputer",
                description: Text("Add a Computer to choose where your chats run."))
        } else {
            Section("Your Computers") {
                ForEach(inventory.computers) { computer in
                    NavigationLink {
                        ComputerDetailsView(services: services, computer: computer, isDefault: inventory.defaultComputerId == computer.id,
                                            cost: inventory.offers.first { $0.id == computer.defaultProfileId }?.costEstimate,
                                            didInspect: updateInventoryRow,
                                            didRemove: removeInventoryRow)
                            .id(computer.userId + "/" + computer.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            ComputerLabel(computer: computer)
                            if inventory.defaultComputerId == computer.id {
                                Text("Account default").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        if let id = inventory.defaultComputerId, !inventory.computers.contains(where: { $0.id == id && $0.selectable }) {
            Section {
                Button("Clear account default") { perform { try await services.computers.preference(nil) } }
            } footer: { Text("Your default Computer is unavailable.") }
        }
        if !offers.isEmpty {
            Section("Available to set up") {
                ForEach(offers) { offer in
                    Button {
                        setupOffer = offer
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Set up \(offer.name)").foregroundStyle(Color.accentColor)
                            Text([offer.location, offer.costEstimate].compactMap { $0 }.joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .confirmationDialog("Set up \(offer.name)?", isPresented: Binding(
                        get: { setupOffer?.id == offer.id },
                        set: { if !$0 && setupOffer?.id == offer.id { setupOffer = nil } }
                    ), titleVisibility: .visible) {
                        Button("Set up Computer") {
                            perform { try await services.computers.create(name: offer.name, profile: offer.id) }
                        }
                        Button(dismissing: "Cancel", role: .cancel)
                    } message: {
                        Text([offer.location, offer.costEstimate].compactMap { $0 }.joined(separator: " · "))
                    }
                }
            }
        }
        if !deletions.isEmpty {
            Section("Unconfirmed deletions") {
                ForEach(deletions) { record in
                    Button { perform { try await services.computers.retryDeletion(record) } } label: {
                        VStack(alignment: .leading) { Text("Check original deletion"); Text(record.id).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        if busy { ProgressView("Updating Computers…") }
    }

    private func updateInventoryRow(_ computer: ExecutionComputer) {
        guard let index = inventory?.computers.firstIndex(where: { $0.id == computer.id && $0.userId == computer.userId }) else { return }
        reloadID = UUID()
        inventory?.computers[index] = computer
    }

    private func removeInventoryRow(_ computer: ExecutionComputer) {
        reloadID = UUID()
        inventory?.computers.removeAll { $0.id == computer.id && $0.userId == computer.userId }
    }

    private func reload() async {
        let request = UUID()
        reloadID = request
        let conversation = chat?.currentChatId
        let selection = chat?.selectionRevision
        do {
            let updated = try await services.computers.inventory(conversation: conversation)
            guard reloadID == request, chat?.currentChatId == conversation else { return }
            try services.computers.checkAuthority()
            if let chat, chat.selectionRevision == selection {
                chat.applyComputerInventory(updated)
            }
            inventory = updated
            if chat == nil { deletions = try await services.computers.pendingDeletions(outside: updated.computers) }
            error = nil
        } catch { if reloadID == request, chat?.currentChatId == conversation, !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func choose(_ id: String?) {
        guard let chat, !chat.isStartingRun else { return }
        let conversation = chat.currentChatId
        perform(refreshAfter: false) {
            if let conversation { try await services.computers.preference(id, conversation: conversation) }
            try services.computers.checkAuthority()
            guard chat.currentChatId == conversation, let inventory else { return }
            chat.needsComputerPreferenceSave = conversation == nil && id != nil
            chat.updateComputerSelection(id, inventory: inventory)
            chat.retainedWorkspaceId = nil
            dismiss()
        }
    }

    private func perform(refreshAfter: Bool = true, _ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await operation()
                if refreshAfter { await reload() }
            } catch {
                if refreshAfter, let failure = error as? NetworkError, failure.definitivelyRejectedComputerOperation {
                    await reload()
                }
                self.error = error.localizedDescription
            }
        }
    }
}

private struct NewComputerSheet: View {
    let service: ComputersService
    let profiles: [String]
    let didCreate: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var profile = ""
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") { TextField("Computer name", text: $name) }
                Section {
                    if profiles.isEmpty {
                        LabeledContent("Execution profile", value: "Server default")
                    } else {
                        Picker("Execution profile", selection: $profile) {
                            Text("Server default").tag("")
                            ForEach(profiles, id: \.self) { Text($0).tag($0) }
                        }.pickerStyle(.menu)
                    }
                }
                if let error { Text(error) }
                if saving { ProgressView("Creating Computer…") }
            }
            .disabled(saving)
            .navigationTitle("New Computer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { create() }
                        .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 80 || (!profile.isEmpty && !profiles.contains(profile)))
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private func create() {
        guard !saving else { return }
        saving = true
        error = nil
        Task {
            do {
                let chosen = profile.trimmingCharacters(in: .whitespacesAndNewlines)
                try await service.create(name: name.trimmingCharacters(in: .whitespacesAndNewlines), profile: chosen.isEmpty ? nil : chosen)
                dismiss()
                await didCreate()
            } catch { self.error = error.localizedDescription }
            saving = false
        }
    }
}

private struct ComputerLabel: View {
    let computer: ExecutionComputer
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(computer.name)
            Text([computer.displayStatus, computer.hosted?.location ?? computer.placement.provider.replacingOccurrences(of: "_", with: " ")]
                .joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
            if let issue = computer.executionIssue {
                Text(issue.guidance).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

extension ExecutionComputer.ExecutionIssue {
    var title: String {
        switch self {
        case .revoked: "Machine access revoked"
        case .offline: "Computer offline"
        case .recoveryRequired: "Recovery required"
        }
    }

    var guidance: String {
        switch self {
        case .revoked: "Ask your operator about retained files or choose another Computer."
        case .offline: "Check that the VM and its GAIA agent are running, then refresh."
        case .recoveryRequired: "Give your operator the Computer ID and affected Run so they can check the agent and retained disk."
        }
    }
}

extension ExecutionComputer {
    var displayStatus: String {
        if let executionIssue { return executionIssue.title }
        if hostedCapacityLimit != nil { return "Waiting for capacity" }
        return status.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

struct ComputerSelectionIssue {
    let title: String
    let guidance: String

    init(computer: ExecutionComputer?) {
        title = computer?.displayStatus ?? "Unavailable"
        guidance = computer?.executionIssue?.guidance ?? "Refresh the Computer list or choose another Computer."
    }
}

struct ComputerSelectionWarning: View {
    let name: String
    let issue: ComputerSelectionIssue
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(alignment: .leading, spacing: 3) {
                Label("\(name) · \(issue.title)", systemImage: "exclamationmark.triangle")
                    .font(.subheadline.weight(.semibold))
                Text(issue.guidance).font(.footnote).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the Computer picker to refresh or change your selection.")
    }
}

private struct ComputerDetailsView: View {
    let services: ServiceBundle
    @Environment(\.dismiss) private var dismiss
    @State var computer: ExecutionComputer
    @State var isDefault: Bool
    let cost: String?
    let didInspect: (ExecutionComputer) -> Void
    let didRemove: (ExecutionComputer) -> Void
    @State private var observationID = UUID()
    @State private var rows: [ComputerWorkspace] = []
    @State private var cursor: String?
    @State private var loaded = false
    @State private var error: String?
    @State private var busy = false
    @State private var pending: ComputersService.Operation?
    @State private var confirmDelete = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        List {
            if let error {
                Section {
                    Text(error)
                    Button("Refresh details") { run { try await refresh() } }
                }
            }
            Section {
                LabeledContent("Status", value: computer.displayStatus)
                if let issue = computer.executionIssue { Text(issue.guidance).font(.subheadline).foregroundStyle(.secondary) }
                if let location = computer.hosted?.location { LabeledContent("Region", value: location) }
                if let cost { LabeledContent("Estimated cost", value: cost) }
                if computer.executionIssue == nil, let limit = computer.hostedCapacityLimit {
                    Text(limit == "provisioned_computers" ? "The server has reached its limit for provisioned Computers." :
                            "The server is waiting for available capacity (\(limit.replacingOccurrences(of: "_", with: " "))).")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if computer.selectable {
                Section {
                    NavigationLink("Use in chat") { chatView(conversation: nil, workspace: nil) }
                    Button(isDefault ? "Clear account default" : "Make account default") {
                        run {
                            try await services.computers.preference(isDefault ? nil : computer.id)
                            isDefault.toggle()
                        }
                    }
                }
            }
            if let resources = computer.resources {
                DisclosureGroup("Resources") {
                    LabeledContent("Workspace CPU", value: "\((Double(resources.workspaceCpuMillis) / 1000).formatted()) cores")
                    LabeledContent("Workspace memory", value: ByteCountFormatter.string(fromByteCount: resources.workspaceMemoryBytes, countStyle: .memory))
                    if let disk = resources.workspaceStorageGiB { LabeledContent("Workspace storage", value: "\(disk) GiB") }
                    if let hardware = resources.hardware { LabeledContent("Host", value: "\(hardware.vcpus) vCPU · \(hardware.memoryGiB) GiB") }
                    if let disk = resources.dataDisk { LabeledContent("Data disk", value: "\(disk.sizeGiB) GiB · \(disk.sku)") }
                    if let size = resources.vmSize { LabeledContent("VM size", value: size) }
                }
            }
            if rows.isEmpty {
                Section("Workspaces") {
                    if !loaded && error == nil { ProgressView("Loading workspaces…") }
                    if loaded { Text("No workspaces").foregroundStyle(.secondary) }
                }
            }
            ForEach(rows) { workspace in
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(workspace.status.replacingOccurrences(of: "_", with: " ").capitalized)
                        if let created = workspace.createdAt.flatMap(accountTimestamp) {
                            Text(created.formatted(date: .abbreviated, time: .shortened))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        if let reason = workspace.recoveryReason { Text(reason.replacingOccurrences(of: "_", with: " ")).font(.subheadline) }
                        if workspace.storageProvisioned == false { Text("Storage unconfirmed").font(.subheadline) }
                        if workspace.waitingForCapacitySince != nil { Text("Waiting for capacity").font(.subheadline) }
                    }
                    if workspace.canWatch {
                        NavigationLink("View desktop") { WorkspaceDesktopView(service: services.computers, workspaceId: workspace.id, expectedParent: workspace.parentRunId, expectedGeneration: workspace.generation) }
                    }
                    if workspace.status == "retained", workspace.durable == true, let conversation = workspace.conversationId {
                        NavigationLink("Continue in original chat") { chatView(conversation: conversation, workspace: workspace.id) }
                    }
                    DisclosureGroup("Workspace ID") {
                        Text(workspace.id).font(.footnote.monospaced()).textSelection(.enabled)
                    }
                } header: {
                    if workspace.id == rows.first?.id { Text("Workspaces") }
                }
            }
            if let cursor { Button("Load more workspaces") { run { try await load(cursor) } } }
            DisclosureGroup("Technical details") {
                LabeledContent("Computer ID", value: computer.id).textSelection(.enabled)
                LabeledContent("Execution profile", value: computer.placement.profileId)
                if let revision = computer.placement.profileRevision { LabeledContent("Profile revision", value: revision) }
                if let revision = computer.revision { LabeledContent("Computer revision", value: String(revision)) }
                if let generation = computer.assignmentGeneration { LabeledContent("Assignment generation", value: String(generation)) }
            }
            if pending != nil || !computer.actions.isEmpty {
                Section("Manage") {
                    if let pending { Button(computer.canCancelStart && pending.action == "stop" ? "Retry cancel start" : "Retry original \(pending.action) request") { operate(pending.action) } }
                    else {
                        ForEach(computer.actions, id: \.self) { action in
                            Button(computer.canCancelStart && action == "stop" ? "Cancel start" : action.capitalized, role: action == "delete" ? .destructive : nil) {
                                if action == "delete" { confirmDelete = true } else { operate(action) }
                            }
                        }
                    }
                }
            }
            if busy { ProgressView("Updating Computer…") }
        }
        .navigationTitle(computer.name)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh details", systemImage: "arrow.clockwise") { run { try await refresh() } }
                    .disabled(busy)
            }
        }
        .disabled(busy)
        .task {
            do {
                pending = try services.computers.pending(computer)
                try await inspect()
                try await load(nil)
            } catch is CancellationError { /* Cancellation needs no error message. */ } catch {
                self.error = error.localizedDescription
            }
        }
        .onDisappear { observationID = UUID() }
        .task(id: scenePhase == .active && computer.hosted != nil && ["starting", "stopping"].contains(computer.status)) {
            while scenePhase == .active && computer.hosted != nil && ["starting", "stopping"].contains(computer.status) {
                do {
                    try await Task.sleep(for: .seconds(5))
                    guard !busy else { continue }
                    try await inspect()
                } catch { if Task.isCancelled || services.computers.authorizationLost { return } }
            }
        }
        .refreshable {
            do { try await refresh() }
            catch is CancellationError { /* Cancellation needs no error message. */ }
            catch { self.error = error.localizedDescription }
        }
        .confirmationDialog("Delete this Computer?", isPresented: $confirmDelete) {
            Button("Delete Computer", role: .destructive) { operate("delete") }
        }
    }

    private func chatView(conversation: String?, workspace: String?) -> some View {
        let model = ChatViewModel(services: services, id: conversation)
        model.needsComputerPreferenceSave = conversation == nil
        model.selectedComputer = computer
        model.computerId = computer.id
        model.retainedWorkspaceId = workspace
        return ChatView(viewModel: model, services: services)
    }

    private func beginObservation() -> UUID {
        let request = UUID()
        observationID = request
        return request
    }

    private func apply(_ latest: ExecutionComputer, request: UUID) throws {
        try services.computers.checkAuthority()
        guard observationID == request, latest.id == computer.id, latest.userId == computer.userId else { throw CancellationError() }
        computer = latest
        didInspect(latest)
    }

    private func inspect() async throws {
        let request = beginObservation()
        do {
            let latest = try await services.computers.inspect(computer)
            try apply(latest, request: request)
        } catch NetworkError.apiError(404, _, "computer_not_found") {
            try removeMissingComputer(request: request)
        }
    }

    private func removeMissingComputer(request: UUID) throws -> Never {
        try services.computers.checkAuthority()
        guard observationID == request else { throw CancellationError() }
        didRemove(computer)
        dismiss()
        throw CancellationError()
    }

    private func refresh() async throws {
        let request = beginObservation()
        let latest = try await services.computers.inventory()
        guard let updated = latest.computers.first(where: { $0.id == computer.id }) else {
            try removeMissingComputer(request: request)
        }
        try apply(updated, request: request)
        pending = try services.computers.pending(computer)
        isDefault = latest.defaultComputerId == computer.id
        try await load(nil)
        error = nil
    }
    private func load(_ next: String?) async throws {
        let result = try await services.computers.workspaces(computer, cursor: next)
        try Task.checkCancellation()
        var seen = Set<String>()
        rows = ((next == nil ? [] : rows) + result.workspaces).filter { seen.insert($0.id).inserted }
        cursor = result.nextCursor
        loaded = true
    }
    private func operate(_ action: String) {
        run {
            defer { pending = try? services.computers.pending(computer) }
            do {
                try await services.computers.operate(action, on: computer)
            } catch let error as NetworkError where error.definitivelyRejectedComputerOperation {
                try? await inspect()
                throw error
            }
            if action == "delete" { dismiss() } else { try await refresh() }
        }
    }
    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await operation() }
            catch is CancellationError { /* Cancellation needs no error message. */ }
            catch { self.error = error.localizedDescription }
        }
    }
}
