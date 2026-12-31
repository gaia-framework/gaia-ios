import GaiaSDK
import SwiftUI

typealias Specialist = CodeSession.Activity.Agent

/// One compact summary per turn. No transcript is fetched until an agent is opened.
struct CodeAgentsView: View {
    let agents: [Specialist]
    let load: AgentTranscriptLoader?

    @State private var expanded = false
    @State private var destination: Destination?

    private struct Destination: Identifiable {
        let id = UUID()
        let agentID: String?
    }

    private var status: String {
        let total = agents.count
        let failed = agents.lazy.filter { $0.status == "failed" }.count
        if failed > 0 { return "\(failed) of \(total) failed" }
        let active = agents.lazy.filter(\.active).count
        if active > 0 { return "\(active) of \(total) active" }
        let stopped = agents.lazy.filter { $0.status == "stopped" }.count
        if stopped > 0 { return "\(stopped) of \(total) stopped" }
        return "\(total) finished"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "person.2")
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 6) {
                                Text("Agents").fontWeight(.medium)
                                Text(status).foregroundStyle(.secondary)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Agents").fontWeight(.medium)
                                Text(status).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        ActivityChevron(expanded: expanded)
                    }
                    .frame(minHeight: activityHitHeight)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("code.agents.expand")
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .help(expanded ? "Hide agents for this turn" : "Show agents for this turn")
                Spacer(minLength: 0)
                Button { destination = Destination(agentID: nil) } label: {
                    Text("Details")
                        .foregroundStyle(.tint)
                        .fixedSize()
                        .frame(minWidth: 44, minHeight: activityHitHeight)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Agent details")
                .accessibilityIdentifier("code.agents.details")
                .help("View assignments and results")
            }
            .font(.callout)
            .multilineTextAlignment(.leading)
            .buttonStyle(.plain)
            if expanded {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(agents) { agent in
                        Button { destination = Destination(agentID: agent.id) } label: {
                            AgentHeading(agent: agent, disclosure: true)
                                .frame(minHeight: activityHitHeight)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("code.agent.open.\(agent.id)")
                        .accessibilityHint("View assignment, workspace and transcript.")
                        .help("View agent transcript")
                    }
                }
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Capsule().fill(.tertiary).frame(width: 2) }
                .padding(.bottom, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(item: $destination) { route in
            AgentBrowser(agents: agents, selected: route.agentID, load: load)
        }
    }
}

struct AgentHeading: View {
    let agent: Specialist
    var disclosure = false

    private var symbol: String {
        switch agent.status {
        case "queued": "clock"
        case "running": "play.circle"
        case "completed": "checkmark.circle"
        case "stopped": "stop.circle"
        case "failed": "exclamationmark.circle"
        default: "questionmark.circle"
        }
    }

    private var statusColor: Color {
        if agent.status == "failed" { return .red }
        return agent.active ? .accentColor : .secondary
    }

    private var status: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            Text(verbatim: agent.status.capitalized)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(statusColor)
    }

    var body: some View {
        let name = Text(verbatim: agent.name).font(.callout.weight(.semibold))
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        name.fixedSize()
                        Spacer(minLength: 4)
                        status.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        name
                        status
                    }
                }
                if disclosure, let outcome = AgentEditState(agent), let label = outcome.label {
                    Label(label, systemImage: outcome.symbol)
                        .font(.caption)
                        .foregroundStyle(outcome == .conflict ? Color.primary : Color.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if disclosure {
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

private struct AgentBrowser: View {
    let agents: [Specialist]
    let selected: String?
    let load: AgentTranscriptLoader?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let selected {
                    detail(selected)
                } else {
                    overview
                }
            }
            .navigationDestination(for: String.self) { detail($0) }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("code.agents.done")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 560, minHeight: 380, idealHeight: 620)
        .background(Color(nsColor: .windowBackgroundColor))
        #else
        .presentationDetents([.large])
        #endif
    }

    @ViewBuilder private func detail(_ id: String) -> some View {
        if let agent = agents.first(where: { $0.id == id }) {
            AgentDetailPage(agent: agent, load: load).id(id)
        } else {
            ContentUnavailableView("Agent unavailable", systemImage: "person.crop.circle.badge.questionmark")
        }
    }

    private var overview: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                group("Active", agents.filter(\.active))
                group("Finished", agents.filter { !$0.active })
            }
            .padding()
        }
        .navigationTitle("Agents")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    @ViewBuilder private func group(_ title: LocalizedStringKey, _ items: [Specialist]) -> some View {
        if !items.isEmpty {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ForEach(items) { agent in
                NavigationLink(value: agent.id) {
                    VStack(alignment: .leading, spacing: 8) {
                        AgentHeading(agent: agent, disclosure: true)
                        Text(verbatim: agent.task).font(.callout)
                        AgentMetadata(agent: agent)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
                    .multilineTextAlignment(.leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("code.agent.details.\(agent.id)")
                .accessibilityHint("View assignment, workspace and transcript.")
                .privacySensitive()
            }
        }
    }
}

struct AgentMetadata: View {
    let agent: Specialist

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: [agent.team, agent.model].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
            if let date = agent.timestamp {
                Text(date.formatted(date: .abbreviated, time: .standard))
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
