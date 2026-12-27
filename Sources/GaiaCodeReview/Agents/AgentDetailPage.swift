import GaiaSDK
import SwiftUI

/// An agent conversation is read-only. Only the lead can import isolated edits.
struct AgentDetailPage: View {
    let agent: Specialist
    let load: AgentTranscriptLoader?

    @State private var transcript = AgentTranscriptModel()
    @State private var showContext = false
    @State private var request: AgentTranscriptModel.Request = .latest
    @State private var retry = 0
    @State private var needsFinalRefresh = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                assignment
                if agent.workspace == "isolated" || agent.workspace == "shared" {
                    AgentWorkspace(agent: agent)
                }
                if let summary = agent.summary, !summary.isEmpty,
                   !isRepeated(summary, in: transcript.messages.last(where: { $0.role == .assistant })) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Result").font(.headline).accessibilityAddTraits(.isHeader)
                        CodeMessage(summary).textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if load != nil, !transcript.unavailable || !transcript.messages.isEmpty {
                    Divider()
                    history
                }
            }
            .padding()
        }
        .privacySensitive()
        .navigationTitle("Agent details")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task(id: retry) {
            await transcript.fetch(request, agentID: agent.id, active: agent.active, load: load)
        }
        .task(id: scenePhase == .active && agent.active) {
            guard scenePhase == .active, agent.active, load != nil else { return }
            while !Task.isCancelled && !transcript.unavailable {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                if transcript.failed == nil {
                    await transcript.fetch(.latest, agentID: agent.id, active: true, load: load)
                }
            }
        }
        .onChange(of: agent.active) {
            // Completion can cancel an in-flight poll. Wait for it (or the
            // user's older page) to release the loader before reading the result.
            needsFinalRefresh = !agent.active
            refreshIfFinished()
        }
        .onChange(of: transcript.loading) {
            refreshIfFinished()
        }
    }

    private var assignment: some View {
        VStack(alignment: .leading, spacing: 10) {
            AgentHeading(agent: agent)
            // The public lead message contains the complete assignment.
            // An older activity may have only its shorter preview.
            if !isRepeated(agent.task, in: transcript.messages.first(where: { $0.role == .lead })) {
                Text(verbatim: agent.task)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            AgentMetadata(agent: agent)
            if let context = agent.context, let percent = context.percentage {
                Button { showContext = true } label: {
                    Label("Context window", systemImage: "circle.dashed")
                        .font(.callout)
                        .frame(minHeight: activityHitHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityHint("Show the context used by this agent.")
                .accessibilityIdentifier("code.agent.context")
                .popover(isPresented: $showContext) {
                    ContextDetails(context: context, percent: percent, model: agent.model)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var history: some View {
        HStack {
            Text("Transcript")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("code.agent.transcript")
            Spacer()
            Button { fetch(.latest) } label: {
                Image(systemName: "arrow.clockwise")
                    .frame(width: activityHitHeight, height: activityHitHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(transcript.loading != nil)
            .accessibilityLabel("Refresh transcript")
            .accessibilityIdentifier("code.agent.refresh")
            .help("Refresh transcript")
        }

        if let failed = transcript.failed {
            VStack(alignment: .leading, spacing: 6) {
                Text("Couldn’t load these messages.").foregroundStyle(.secondary)
                Button("Try again") { fetch(failed) }
                    .accessibilityIdentifier("code.agent.retry")
            }
        } else if transcript.loading == .earlier || transcript.loading != nil && transcript.messages.isEmpty {
            ProgressView("Loading messages…").frame(maxWidth: .infinity)
        } else if transcript.before != nil {
            Button { fetch(.earlier) } label: {
                Label("Earlier messages", systemImage: "arrow.up")
                    .font(.callout)
                    .frame(minHeight: activityHitHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("code.agent.earlier")
            .disabled(transcript.loading != nil)
        } else if transcript.messages.isEmpty {
            Text(agent.active ? "Waiting for the first update…" : "No additional messages were recorded.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }

        ForEach(transcript.messages) { message in
            AgentEvent(message: message, name: agent.name)
        }
    }

    private func refreshIfFinished() {
        guard needsFinalRefresh, transcript.loading == nil else { return }
        needsFinalRefresh = false
        fetch(.latest)
    }

    private func fetch(_ operation: AgentTranscriptModel.Request) {
        request = operation
        retry += 1
    }

    private func isRepeated(_ preview: String, in message: CodeAgentTranscript.Message?) -> Bool {
        guard let message else { return false }
        let omitted = preview.hasSuffix("...") ? 3 : preview.hasSuffix("…") ? 1 : 0
        let prefix = preview.dropLast(omitted)
        let query = prefix.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !query.isEmpty else { return false }
        return message.text.split(whereSeparator: \.isWhitespace).joined(separator: " ").contains(query)
    }
}

private struct AgentEvent: View {
    let message: CodeAgentTranscript.Message
    let name: String

    private var title: String {
        switch message.role {
        case .lead: "Lead agent"
        case .assistant: name
        case .tool: "Tool"
        case .status: "Status"
        }
    }

    private var symbol: String {
        switch message.role {
        case .lead: "person.2"
        case .assistant: "person"
        case .tool: "terminal"
        case .status: "info.circle"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol).accessibilityHidden(true)
                Text(verbatim: title).fontWeight(.semibold)
                if let date = message.timestamp {
                    Text(date.formatted(date: .omitted, time: .standard))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .font(.caption)
            .accessibilityElement(children: .combine)

            Group {
                switch message.role {
                case .tool:
                    Text(verbatim: message.text)
                        .font(.callout.monospaced())
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                case .status:
                    Text(verbatim: message.text).font(.callout).foregroundStyle(.secondary)
                case .lead, .assistant:
                    CodeMessage(message.text)
                }
            }
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AgentWorkspace: View {
    let agent: Specialist
    @Environment(\.colorScheme) private var scheme

    private var integration: LocalizedStringKey {
        if agent.workspace == "shared" {
            return "This agent works in the task files with revision and approval checks."
        }
        return switch agent.integration {
        case "applied": "The lead agent imported these edits."
        case "conflict": "Import blocked by conflicting changes."
        case "discarded": "These edits were discarded."
        case "pending": "Waiting for the lead agent to import these edits."
        default: "Edits stay separate until the lead agent imports them."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(agent.workspace == "shared" ? "Shared workspace" : "Isolated workspace",
                  systemImage: agent.workspace == "shared" ? "person.2" : "square.on.square")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(integration)
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("code.agent.integration")

            if let changes = agent.changes, !changes.isEmpty {
                Divider()
                ForEach(changes, id: \.path) { file in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: file.path)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("+\(file.additions)")
                            .foregroundStyle(scheme == .dark ? Color.green : Color(red: 0.02, green: 0.42, blue: 0.19))
                            .fixedSize()
                        Text("−\(file.deletions)")
                            .foregroundStyle(scheme == .dark ? Color.red : Color(red: 0.72, green: 0.13, blue: 0.12))
                            .fixedSize()
                    }
                    .font(.caption.monospaced())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(file.path), \(file.additions) additions, \(file.deletions) deletions")
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
    }
}
