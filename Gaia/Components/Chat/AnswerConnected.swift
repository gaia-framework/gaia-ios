import GaiaSDK
import SwiftUI

struct AnswerServices {
    let scheduledTasksService: ScheduledTasksService
    let connectedDeviceService: ConnectedDeviceService
    let workflowsService: WorkflowsService
    let mediaLibraryService: MediaClient
    let activity: ActivityClient
    let bundle: ServiceBundle?

    init(_ services: ServiceBundle) {
        scheduledTasksService = services.scheduledTasksService
        connectedDeviceService = services.connectedDeviceService
        workflowsService = services.workflowsService
        mediaLibraryService = services.mediaLibraryService
        activity = services.activity
        bundle = services
    }

    #if DEBUG
    init(_ client: GaiaClient) {
        scheduledTasksService = client.tasks
        connectedDeviceService = client.connectedDevices
        workflowsService = client.workflows
        mediaLibraryService = client.media
        activity = client.activity
        bundle = nil
    }
    #endif
}

/// Only a user gesture can read an account panel. Filtering happens after the
/// authorized response and no account data flows back to bindings or the model.
struct AnswerConnected: View {
    let node: InteractiveAnswer.Node
    let reminder: Bool
    let context: AnswerContext?
    @Bindable var state: AnswerReminderState = .init()
    @State private var open = false
    @State private var result: String?

    private var draft: String {
        var seen = Set<String>()
        return ([node.value] + node.items.map(\.line)).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: "\n")
    }

    var body: some View {
        if !node.label.isEmpty {
            Text(verbatim: node.label).font(.headline).accessibilityAddTraits(.isHeader)
        }
        if let context, context.current, let services = context.services {
            if node.kind != .button {
                AnswerPanel(node: node, context: context, services: services)
            } else if reminder {
                DisclosureGroup("Review reminders", isExpanded: $state.expanded) {
                    Text("Each reminder sends a one-time message in a dedicated conversation. No AI task will run.")
                        .font(.footnote).foregroundStyle(.secondary)
                    ForEach(node.items.indices, id: \.self) { i in
                        AnswerReminder(initial: node.items[i].line, service: services.scheduledTasksService,
                                       context: context, state: state.item(at: i))
                    }
                    Button("Close review", role: .cancel) { state.expanded = false }
                        .frame(minHeight: 44)
                }
            } else if !draft.isEmpty {
                DisclosureGroup("Review message", isExpanded: $open) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(verbatim: draft).textSelection(.enabled)
                        Text("You can edit this in chat. Nothing is sent until you send it.").font(.footnote)
                        ViewThatFits(in: .horizontal) {
                            HStack { draftActions(context) }.fixedSize(horizontal: true, vertical: false)
                            VStack(alignment: .leading) { draftActions(context) }
                        }
                    }.padding(.top, 8)
                }.onChange(of: draft) { _, _ in open = false; result = nil }
                if let result { Text(result).font(.footnote).foregroundStyle(.secondary) }
            }
        } else {
            Text("Open the original conversation in GAIA to use these controls.").font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func draftActions(_ context: AnswerContext) -> some View {
        Button("Add to composer") {
            guard context.current else { return }
            if context.insertDraft(draft) {
                result = "Added to your draft."
                open = false
            } else { result = "Finish or clear your current draft and attachments first." }
        }.buttonStyle(.bordered)
        Button("Cancel", role: .cancel) {
            open = false
            result = nil
        }.frame(minHeight: 44)
    }
}

/// A card owns these reviews across tab and mode changes. Index by item position
/// because the displayed text can change when another control updates.
@Observable
final class AnswerReminderState {
    var expanded = false
    @ObservationIgnored private var items: [Int: Item] = [:]

    func item(at index: Int) -> Item {
        if let item = items[index] { return item }
        let item = Item()
        items[index] = item
        return item
    }

    @Observable
    final class Item {
        var text: String?
        var date = Date().addingTimeInterval(3600)
        var expired = false
        private(set) var saving = false
        private(set) var result: String?

        @MainActor
        func save(initial: String, service: ScheduledTasksService, context: AnswerContext) {
            guard !saving, result == nil, context.current else { return }
            guard date > Date() else { expired = true; return }
            var draft = ScheduledTaskDraft()
            draft.date = date
            draft.text = text ?? initial
            guard !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            text = draft.text
            saving = true
            Task {
                defer { saving = false }
                guard context.current else { return }
                do {
                    _ = try await service.save(original: nil, draft: draft)
                    result = "Reminder saved"
                } catch {
                    result = "Couldn’t confirm. Check scheduled tasks before trying again."
                }
            }
        }
    }
}

private struct AnswerReminder: View {
    let initial: String
    let service: ScheduledTasksService
    let context: AnswerContext
    @Bindable var state: AnswerReminderState.Item

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                TextField("Reminder", text: Binding(get: { state.text ?? initial }, set: { state.text = $0 }), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                ViewThatFits(in: .horizontal) {
                    DatePicker("Date and time", selection: $state.date).fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading) {
                        AnswerDatePicker(label: "Date", selection: $state.date, displayedComponents: .date)
                        AnswerDatePicker(label: "Time", selection: $state.date, displayedComponents: .hourAndMinute)
                    }
                }.onChange(of: state.date) { _, _ in state.expired = false }
            }.disabled(state.saving || state.result != nil)
            if let result = state.result {
                Text(result).font(.footnote)
            } else {
                if state.expired || state.date <= Date() {
                    Text("Choose a future date and time.").font(.footnote)
                }
                Button(state.saving ? "Saving…" : "Save reminder") {
                    state.save(initial: initial, service: service, context: context)
                }
                .disabled(state.saving || state.date <= Date()
                    || (state.text ?? initial).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .buttonStyle(.bordered)
            }
        }.padding(.vertical, 10)
    }
}

private struct AnswerPanel: View {
    struct Row {
        let title: String
        let detail: String
        let destination: Destination
        enum Destination {
            case task(String), workflow(String), device, chat(String, String), library(String)
        }
    }

    let node: InteractiveAnswer.Node
    let context: AnswerContext
    let services: AnswerServices
    @Environment(\.libraryRouter) private var router
    @Environment(\.dynamicTypeSize) private var typeSize

    // Hiding and immediately reopening the same page must start a fresh request.
    private enum Phase: Equatable {
        case closed, loading(UUID, String?), loaded, failed(String?)
    }
    @State private var phase = Phase.closed
    @State private var rows: [Row] = []
    @State private var cursor: String?
    @State private var partial = false
    @State private var taskID: String?

    private var matches: [Row] {
        let query = node.value.trimmingCharacters(in: .whitespacesAndNewlines)
        return rows.filter { query.isEmpty || ($0.title + " " + $0.detail).localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        let name = if node.kind == .image {
            "images"
        } else if node.kind == .approvals {
            "pending approvals"
        } else {
            node.kind.rawValue
        }
        let visible = matches
        let open = phase != .closed
        VStack(alignment: .leading, spacing: 10) {
            Button(open ? "Hide my \(name)" : "Show my \(name)", systemImage: "lock") {
                if open {
                    phase = .closed
                    rows = []
                    cursor = nil
                    partial = false
                } else {
                    phase = .loading(UUID(), nil)
                }
            }
            .buttonStyle(.bordered)
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            if open {
                Text("Only visible to you. Results stay out of the chat.").font(.caption).foregroundStyle(.secondary)
                if partial { Text("Some activity sources are unavailable.").font(.footnote) }
                ForEach(visible.indices, id: \.self) { i in
                    let row = visible[i]
                    Button { navigate(row.destination) } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(verbatim: row.title).lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                                Text(verbatim: row.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).accessibilityHidden(true)
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                switch phase {
                case .closed:
                    EmptyView()
                case .loading:
                    ProgressView("Loading \(name)…")
                case .failed(let after):
                    Text("Couldn’t load these items.").font(.footnote)
                    Button("Retry") { phase = .loading(UUID(), after) }.buttonStyle(.bordered)
                case .loaded:
                    if visible.isEmpty {
                        Text(cursor == nil ? "No matching items." : "No matches in the items loaded so far.")
                            .font(.footnote)
                    }
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading))
                        : AnyLayout(HStackLayout())
                    layout {
                        Button("Refresh") { phase = .loading(UUID(), nil) }
                        if let cursor { Button("Load more") { phase = .loading(UUID(), cursor) } }
                    }.buttonStyle(.bordered)
                }
            }
        }
        .task(id: phase) { [phase] in
            if case .loading(_, let next) = phase { await load(next, request: phase) }
        }
        .sheet(isPresented: Binding(get: { taskID != nil }, set: { if !$0 { taskID = nil } })) {
            if let router, let taskID, context.current, let bundle = services.bundle {
                NavigationStack { ScheduledTasksView(services: bundle, taskID: taskID) }.environmentObject(router)
            }
        }
    }

    private func navigate(_ destination: Row.Destination) {
        guard context.current, let router else { return }
        switch destination {
        case .task(let id): taskID = id
        case .device: router.requestConnectedDevices()
        case .workflow(let id): router.workflowRequest = .definition(id)
        case .chat(let id, let run):
            router.openConversation(.init(id: id, runId: run, approvalRequestId: nil))
        case .library(let id): router.libraryRequest = .init(mediaId: id)
        }
    }

    private func load(_ next: String?, request: Phase) async {
        guard context.current, phase == request, !Task.isCancelled else { return }
        do {
            var following: String?
            var incomplete = false
            let page: [Row]
            switch node.kind {
            case .tasks:
                page = try await services.scheduledTasksService.list().map {
                    Row(title: $0.text, detail: $0.status + " · " + $0.nextTriggerAt, destination: .task($0.id))
                }
            case .devices:
                page = try await services.connectedDeviceService.listDevices().map {
                    Row(title: $0.label ?? $0.deviceName ?? $0.runtimeKind, detail: $0.status, destination: .device)
                }
            case .workflows:
                let result = try await services.workflowsService.listPage(cursor: next)
                following = result.nextCursor
                page = result.workflows.map {
                    let statusText: String = if $0.status == "archived" {
                        "Archived"
                    } else if $0.publishedVersion == nil { "Draft" } else { "Published" }
                    return Row(title: $0.name, detail: statusText,
                        destination: .workflow($0.id))
                }
            case .approvals:
                let result = try await services.activity.list(.now, after: next)
                following = result.nextCursor
                incomplete = !result.partial.isEmpty
                page = result.items.compactMap {
                    guard $0.source == "run", $0.status == "waiting_for_approval", let conversation = $0.conversationId else { return nil }
                    return Row(title: $0.title, detail: "Review in chat", destination: .chat(conversation, $0.sourceId))
                }
            case .image, .media:
                let result = try await services.mediaLibraryService.listMedia(cursor: next, type: node.kind == .image ? .image : nil)
                following = result.nextCursor
                page = result.items.compactMap { media in
                    guard [.image, .audio, .video].contains(media.type), node.kind != .image || media.type == .image,
                          media.mimeType?.hasPrefix(media.type.rawValue + "/") == true else { return nil }
                    // Only the authenticated Library handles playback and signed URLs.
                    return Row(title: media.fileName ?? media.uppercaseFormat, detail: media.type.rawValue,
                               destination: .library(media.id))
                }
            default: return
            }
            guard context.current, phase == request, !Task.isCancelled else { return }
            partial = incomplete || (next != nil && partial)
            rows = (next == nil ? [] : rows) + page
            cursor = following == next ? nil : following
            phase = .loaded
        } catch {
            guard context.current, phase == request, !Task.isCancelled else { return }
            phase = .failed(next)
        }
    }
}
