import GaiaSDK
import SwiftUI

extension AgentTeam {
    /// Group roots and their dependents into stages. Preserve plan order within each stage.
    var stages: [[AgentTeamTask]] {
        var stages: [[AgentTeamTask]] = []
        var remaining = tasks
        var visited: Set<String> = []
        while !remaining.isEmpty {
            let eligible = remaining.filter { visited.isSuperset(of: $0.dependsOn) }
            guard !eligible.isEmpty else {
                // A partial response can omit an upstream task. Keep its dependents inspectable.
                stages.append(remaining)
                break
            }
            visited.formUnion(eligible.map(\.key))
            remaining.removeAll { visited.contains($0.key) }
            stages.append(eligible)
        }
        return stages
    }

    func matchesMessage(_ note: AgentTeamNote, query: String) -> Bool {
        if query.isEmpty || note.text.localizedCaseInsensitiveContains(query) { return true }
        return assignmentLabel(taskKey: note.from, childRunId: note.senderRunId).localizedCaseInsensitiveContains(query)
            || assignmentLabel(taskKey: note.to, childRunId: note.recipientRunId).localizedCaseInsensitiveContains(query)
    }

    var noteThreads: [[AgentTeamNote]] {
        var rootByID: [String: String] = [:]
        var threads: [String: [AgentTeamNote]] = [:]
        var roots: [String] = []
        for note in notes {
            let root = note.replyTo.flatMap { rootByID[$0] } ?? note.id
            if threads[root] == nil { roots.append(root) }
            rootByID[note.id] = root
            threads[root, default: []].append(note)
        }
        return roots.compactMap { threads[$0] }
    }
}

struct TeamDependencyMap: View {
    let board: AgentTeam
    let context: TeamPlanSections
    @State private var selected: String?

    var body: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(Array(board.stages.enumerated()), id: \.offset) { index, stage in
                    Section("Stage \(index + 1)") {
                        ForEach(stage, id: \.key) { task in
                            VStack(alignment: .leading, spacing: 10) {
                                NavigationLink {
                                    List { context.taskSection(task, on: board, readOnly: true) }
                                        .gaiaReadableListContent()
                                        .navigationTitle(board.taskLabel(task.key))
                                        .navigationBarTitleDisplayMode(.inline)
                                } label: {
                                    TeamStatusRow(task: task, board: board)
                                }.accessibilityHint("Review requirements, evidence and attempts")
                                Text(task.instructions).font(.subheadline).textSelection(.enabled)
                                edges(task.dependsOn, title: "Requires", icon: "arrow.up", proxy: proxy)
                                let downstream = board.tasks.filter { $0.dependsOn.contains(task.key) }.map(\.key)
                                edges(downstream, title: "Unlocks", icon: "arrow.down", proxy: proxy)
                            }
                            .padding(.vertical, 5)
                            .id(task.key)
                            .listRowBackground(selected == task.key ? Color.accentColor.opacity(0.12) : nil)
                        }
                    }
                }
            }
            .gaiaReadableListContent()
            .navigationTitle("Dependencies")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder private func edges(_ keys: [String], title: String, icon: String, proxy: ScrollViewProxy) -> some View {
        ForEach(keys, id: \.self) { key in
            Button {
                selected = key
                proxy.scrollTo(key, anchor: .center)
            } label: {
                Label("\(title) · \(board.taskLabel(key))", systemImage: icon)
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(.borderless)
                .disabled(!board.tasks.contains(where: { $0.key == key }))
        }
    }
}

extension AgentTeamKnowledge {
    func matches(_ query: String) -> Bool {
        query.isEmpty || [taskKey, key, text, rootRunId].contains { $0.localizedCaseInsensitiveContains(query) }
            || artifacts.contains { artifact in
                [artifact.key, artifact.title, artifact.text].contains { $0.localizedCaseInsensitiveContains(query) }
            }
    }
}

private struct TeamKnowledgeDetails: View {
    let item: AgentTeamKnowledge

    var body: some View {
        List {
            Section("Accepted finding") {
                Text(item.text).textSelection(.enabled)
            }
            ForEach(item.artifacts, id: \.key) { artifact in
                Section {
                    Text(artifact.title).font(.headline)
                    Text(artifact.text).textSelection(.enabled)
                } header: {
                    Text("\(artifact.key) · v\(artifact.version)")
                }
            }
            Section("Source") {
                TeamDetail(label: "Task", value: item.taskKey)
                TeamDetail(label: "Earlier run", value: item.rootRunId)
            }
        }
        .gaiaReadableListContent()
        .navigationTitle(item.key)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct TeamWorkspace: View {
    let board: AgentTeam
    let services: ServiceBundle
    let audioPlaybackAllowed: Bool
    @State private var query = ""

    private var groups: [(key: String, versions: [AgentTeamArtifact])] {
        let grouped = Dictionary(grouping: board.artifacts ?? [], by: \.key)
        return grouped.keys.sorted().compactMap { key in
            let versions = (grouped[key] ?? []).sorted { $0.version > $1.version }
            guard query.isEmpty || key.localizedCaseInsensitiveContains(query)
                    || versions.contains(where: { artifact in
                        [artifact.title, artifact.taskKey, artifact.text].contains { $0.localizedCaseInsensitiveContains(query) }
                    }) else { return nil }
            return (key, versions)
        }
    }

    var body: some View {
        List {
            let previous = (board.knowledge ?? []).filter { $0.matches(query) }
            if !previous.isEmpty {
                Section {
                    ForEach(Array(previous.enumerated()), id: \.offset) { _, item in
                        NavigationLink {
                            TeamKnowledgeDetails(item: item)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Label(item.key, systemImage: "books.vertical").font(.headline)
                                Text("Earlier task · \(item.taskKey)").font(.caption).foregroundStyle(.secondary)
                                Text(item.text).font(.subheadline).lineLimit(2)
                            }
                        }
                    }
                } header: {
                    Text("Project knowledge")
                } footer: {
                    Text("Accepted findings and linked text from successful runs of this team in this project. Open a finding to check its source.")
                }
            }
            if groups.isEmpty && previous.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView("No artifacts yet", systemImage: "folder",
                        description: Text("When workers publish deliverables, you can compare revisions and open evidence here."))
                } else { ContentUnavailableView.search(text: query) }
            }
            ForEach(groups, id: \.key) { group in
                Section(group.key) {
                    ForEach(group.versions, id: \.version) { artifact in
                        NavigationLink {
                            TeamArtifactDetails(artifact: artifact, board: board, services: services,
                                                audioPlaybackAllowed: audioPlaybackAllowed)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Label(artifact.title, systemImage: "doc.text").font(.headline)
                                let source = board.assignmentLabel(taskKey: artifact.taskKey, childRunId: artifact.childRunId)
                                Text("v\(artifact.version) · \(source)")
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(artifact.text).font(.subheadline).lineLimit(2)
                            }
                        }
                    }
                }
            }
        }
        .gaiaReadableListContent()
        .navigationTitle("Workspace").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search workspace")
    }
}

struct TeamArtifactDetails: View {
    let artifact: AgentTeamArtifact
    let board: AgentTeam
    let services: ServiceBundle
    let audioPlaybackAllowed: Bool

    var body: some View {
        List {
            Section {
                Text(artifact.title).font(.headline)
                TeamDetail(label: "Published by", value: board.assignmentLabel(
                    taskKey: artifact.taskKey, childRunId: artifact.childRunId))
                if let task = board.tasks.first(where: { $0.key == artifact.taskKey }),
                   let attempt = task.attempts.first(where: { $0.childRunId == artifact.childRunId }) {
                    if let revision = attempt.revision {
                        LabeledContent("Task revision", value: String(revision))
                    }
                }
                LabeledContent("Published", value: SubagentActivity.timestamp(artifact.createdAt) ?? artifact.createdAt)
            }
            Section("Version \(artifact.version)") {
                Text(artifact.text).textSelection(.enabled)
                ShareLink(item: artifact.text)
                ForEach(Array(Set(artifact.mediaIds ?? [])).sorted(), id: \.self) { id in
                    NavigationLink {
                        MediaLibraryView(services: services, initialMediaId: id)
                    } label: {
                        Label("Open attachment · \(id.prefix(8))", systemImage: "paperclip")
                    }.disabled(!audioPlaybackAllowed)
                        .accessibilityHint(audioPlaybackAllowed ? "Open in Media Library" : "Available after the call ends")
                }
            }
            if let prior = board.artifacts?.first(where: { $0.key == artifact.key && $0.version == artifact.version - 1 }) {
                Section("Compare revisions") {
                    DisclosureGroup("Previous version · v\(prior.version)") {
                        Text(prior.text).textSelection(.enabled)
                    }
                }
            }
        }
        .gaiaReadableListContent()
        .navigationTitle(artifact.key).navigationBarTitleDisplayMode(.inline)
    }
}

/// Always resolve a preview through its attempt. Never follow a server-provided URL.
struct TeamFullResult: View {
    let childRunId: String
    let runs: RunsService
    @State private var text: String?
    @State private var failed = false

    var body: some View {
        List {
            if let text {
                Text(text).textSelection(.enabled)
            } else if failed {
                Text("Couldn’t retrieve this result. Open the assignment to review its history.")
                Button("Try again") { Task { await load() } }
            } else { ProgressView("Loading result…") }
        }
        .gaiaReadableListContent()
        .navigationTitle("Full result").navigationBarTitleDisplayMode(.inline)
        .task(id: childRunId) { await load() }
    }

    private func load() async {
        text = nil
        failed = false
        let generation = runs.authorizationGeneration
        guard UUID(uuidString: childRunId) != nil else { failed = true; return }
        do {
            let result = try await runs.getRunResult(childRunId)
            guard !Task.isCancelled, generation == runs.authorizationGeneration, result.runId == childRunId else {
                failed = true
                return
            }
            let lines = result.message?.content.filter { $0.type == "text" }.compactMap(\.text) ?? []
            text = lines.isEmpty ? "No text result available." : lines.joined(separator: "\n")
        } catch { failed = true }
    }
}

private protocol TeamRequirementValues {
    var expectedResult: String? { get }
    var maxRequests: Int? { get }
    var resultSchema: AgentTeamResultSchema? { get }
    var requiredFindings: [String]? { get }
    var requiredArtifacts: [String]? { get }
    var resources: [String]? { get }
    var readResources: [String]? { get }
    var independentReview: Bool? { get }
    var maxAttempts: Int? { get }
}

extension AgentTeamTask: TeamRequirementValues {}
extension AgentTeamRequirements: TeamRequirementValues {
    func matches(_ task: AgentTeamTask) -> Bool {
        maxRequests == task.maxRequests && resultSchema == task.resultSchema
            && expectedResult == task.expectedResult && requiredFindings == task.requiredFindings
            && requiredArtifacts == task.requiredArtifacts && resources == task.resources && readResources == task.readResources
            && independentReview == task.independentReview && maxAttempts == task.maxAttempts
    }
}

struct TeamRequirementsDetails: View {
    private let task: any TeamRequirementValues
    private let attempts: Int?

    init(task: AgentTeamTask) {
        self.task = task
        attempts = task.attempts.count
    }

    init(contract: AgentTeamRequirements) {
        task = contract
        attempts = nil
    }

    var body: some View {
        if let calls = task.maxRequests {
            LabeledContent("Model call limit", value: String(calls))
        }
        if let schema = task.resultSchema {
            let rows = schema.properties.keys.sorted().map { key in
                let optional = schema.required.contains(key) ? "required" : "optional"
                let type = schema.properties[key]?.type ?? "unknown"
                return "\(key) · \(type) · \(optional)"
            }
            TeamDetail(label: "Structured result", value: rows.joined(separator: "\n"))
        }
        if let expected = task.expectedResult { TeamDetail(label: "Exact result", value: expected) }
        if let keys = task.requiredFindings, !keys.isEmpty {
            TeamDetail(label: "Required findings", value: keys.joined(separator: ", "))
        }
        if let keys = task.requiredArtifacts, !keys.isEmpty {
            TeamDetail(label: "Required artifacts", value: keys.joined(separator: ", "))
        }
        if let keys = task.readResources, !keys.isEmpty {
            TeamDetail(label: "Shared resources (read only)", value: keys.joined(separator: ", "))
        }
        if let keys = task.resources, !keys.isEmpty {
            TeamDetail(label: "Exclusive resources", value: keys.joined(separator: ", "))
        }
        if task.independentReview == true {
            Label("Independent reviewer required", systemImage: "person.badge.shield.checkmark").font(.footnote)
        }
        if let limit = task.maxAttempts {
            LabeledContent("Attempts", value: attempts.map { "\($0) of \(limit)" } ?? String(limit)).font(.footnote)
        }
        if attempts == nil && task.resultSchema == nil && task.maxRequests == nil &&
            task.expectedResult == nil && task.requiredFindings?.isEmpty != false &&
            task.requiredArtifacts?.isEmpty != false && task.resources?.isEmpty != false && task.readResources?.isEmpty != false &&
            task.independentReview != true && task.maxAttempts == nil {
            Text("No additional requirements.")
        }
    }
}


struct TeamArtifactSelection: View {
    let board: AgentTeam
    let task: AgentTeamTask
    @Binding var selection: Set<String>

    var body: some View {
        let artifacts = board.availableArtifacts(for: task)
        if !artifacts.isEmpty {
            DisclosureGroup("Attach artifacts · \(selection.count) of 4") {
                ForEach(artifacts, id: \.key) { artifact in
                    Toggle(isOn: Binding(get: { selection.contains(artifact.key) }, set: { enabled in
                        if enabled { selection.insert(artifact.key) } else { selection.remove(artifact.key) }
                    })) {
                        let required = task.requiredArtifacts?.contains(artifact.key) == true
                        let suffix = required ? " · Required" : ""
                        TeamDetail(label: "\(artifact.key) · v\(artifact.version)\(suffix)", value: artifact.title)
                    }
                    .disabled(selection.count >= 4 && !selection.contains(artifact.key))
                    DisclosureGroup("Read \(artifact.title)") {
                        Text(artifact.text).textSelection(.enabled)
                    }
                }
            }
        }
    }
}
