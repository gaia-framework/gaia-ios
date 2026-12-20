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
    @State private var open = false
    @State private var result: String?

    private var draft: String {
        var seen = Set<String>()
        return ([node.value] + node.items.map(\.line)).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: "\n")
    }

    var body: some View {
        if !node.label.isEmpty { Text(verbatim: node.label).font(.headline) }
        if let context, context.current, let services = context.services {
            if node.kind != .button {
                AnswerPanel(node: node, context: context, services: services)
            } else if reminder {
                DisclosureGroup("Review reminders", isExpanded: $open) {
                    Text("Each reminder sends a one-time message in a dedicated conversation. No AI task will run.")
                        .font(.footnote).foregroundStyle(.secondary)
                    ForEach(node.items.indices, id: \.self) { i in
                        AnswerReminder(initial: node.items[i].line, service: services.scheduledTasksService, context: context)
                    }
                }
            } else if !draft.isEmpty {
                DisclosureGroup("Review message", isExpanded: $open) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(verbatim: draft)
                        Text("You can edit this in chat. Nothing is sent until you send it.").font(.footnote)
                        Button("Add to composer") {
                            guard context.current else { return }
                            if context.insertDraft(draft) {
                                result = "Added to your draft."
                                open = false
                            } else { result = "Finish or clear your current draft and attachments first." }
                        }.buttonStyle(.bordered)
                    }.padding(.top, 8)
                }.onChange(of: draft) { _, _ in open = false; result = nil }
                if let result { Text(result).font(.footnote).foregroundStyle(.secondary) }
            }
        } else {
            Text("Open the original conversation in GAIA to use these controls.").font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct AnswerReminder: View {
    let initial: String
    let service: ScheduledTasksService
    let context: AnswerContext
    @State private var text: String?
    @State private var date = Date().addingTimeInterval(3600)
    @State private var saving = false
    @State private var result: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Reminder", text: Binding(get: { text ?? initial }, set: { text = $0 }), axis: .vertical)
                .textFieldStyle(.roundedBorder)
            DatePicker("Date and time", selection: $date)
            if let result { Text(result).font(.footnote) }
            else {
                Button(saving ? "Saving…" : "Save reminder") {
                    guard !saving, context.current, date > Date() else { return }
                    saving = true
                    var draft = ScheduledTaskDraft()
                    draft.date = date
                    draft.text = text ?? initial
                    text = draft.text
                    Task {
                        guard context.current else { return }
                        do {
                            _ = try await service.save(original: nil, draft: draft)
                            result = "Reminder saved"
                        } catch {
                            result = "Couldn’t confirm. Check scheduled tasks before trying again."
                        }
                        saving = false
                    }
                }
                .disabled(date <= Date() || (text ?? initial).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .buttonStyle(.bordered)
            }
        }.padding(.vertical, 10).disabled(saving || result != nil)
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
    @State private var open = false
    @State private var rows: [Row] = []
    @State private var cursor: String?
    @State private var loading = false
    @State private var partial = false
    @State private var failed = false
    @State private var taskID: String?

    private var matches: [Row] {
        let query = node.value.trimmingCharacters(in: .whitespacesAndNewlines)
        return rows.filter { query.isEmpty || ($0.title + " " + $0.detail).localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        let name = node.kind == .image ? "images" : node.kind == .approvals ? "pending approvals" : node.kind.rawValue
        let visible = matches
        VStack(alignment: .leading, spacing: 10) {
            Button(open ? "Hide my \(name)" : "Show my \(name)", systemImage: "lock") { open.toggle() }
                .buttonStyle(.bordered)
            if open {
                Text("Only visible to you. Results stay out of the chat.").font(.caption).foregroundStyle(.secondary)
                if partial { Text("Some activity sources are unavailable.").font(.footnote) }
                ForEach(visible.indices, id: \.self) { i in
                    let row = visible[i]
                    Button { navigate(row.destination) } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(verbatim: row.title).lineLimit(3)
                                Text(verbatim: row.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption)
                        }.frame(minHeight: 40)
                    }.buttonStyle(.plain)
                }
                if failed { Text("Couldn’t load these items.").font(.footnote) }
                else if !loading && visible.isEmpty { Text("No matching items.").font(.footnote) }
                if loading { ProgressView() }
                else {
                    HStack {
                        Button(failed ? "Retry" : "Refresh") { Task { await load(nil) } }
                        if let cursor { Button("Load more") { Task { await load(cursor) } } }
                    }.buttonStyle(.bordered)
                }
            }
        }
        .task(id: open) {
            if open { await load(nil) }
            else { rows = []; cursor = nil; failed = false }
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

    private func load(_ next: String?) async {
        guard context.current, open, !loading else { return }
        loading = true
        failed = false
        defer { loading = false }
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
                    Row(title: $0.name, detail: $0.status == "archived" ? "Archived" : ($0.publishedVersion == nil ? "Draft" : "Published"),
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
            guard context.current, open, !Task.isCancelled else { return }
            partial = incomplete || (next != nil && partial)
            rows = (next == nil ? [] : rows) + page
            cursor = following == next ? nil : following
        } catch {
            if context.current && !Task.isCancelled { failed = true }
        }
    }
}
