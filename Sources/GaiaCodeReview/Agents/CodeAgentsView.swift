import GaiaSDK
import SwiftUI

private typealias Specialist = CodeSession.Activity.Agent

/// One summary belongs to one coding turn. It stays reachable even when the
/// command timeline is collapsed or the lead agent has already finished.
struct CodeAgentsView: View {
    let agents: [CodeSession.Activity.Agent]

    @State private var expanded = false
    @State private var inspect = false

    private var status: String {
        let active = agents.filter(\.active).count
        let failed = agents.filter { $0.status == "failed" }.count
        if active > 0 { return "\(active) active" }
        if failed > 0 { return "\(failed) failed" }
        return "\(agents.count) finished"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "person.2")
                        Text("Agents").fontWeight(.medium)
                        Text(status).foregroundStyle(.secondary)
                        ActivityChevron(expanded: expanded)
                    }
                    .frame(minHeight: activityHitHeight)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("code.agents.expand")
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .help("Show agents for this turn")
                Spacer(minLength: 0)
                Button { inspect = true } label: {
                    Text("Details")
                        .foregroundStyle(.tint)
                        .frame(minWidth: 44, minHeight: activityHitHeight)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Agent details")
                .accessibilityIdentifier("code.agents.details")
                .help("View assignments and results")
            }
            .font(.callout)
            .buttonStyle(.plain)
            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(agents) { agent in
                        AgentHeading(agent: agent)
                    }
                }
                .padding(.leading, 12)
                .padding(.vertical, 4)
                .overlay(alignment: .leading) { Capsule().fill(.tertiary).frame(width: 2) }
            }
        }
        .sheet(isPresented: $inspect) { AgentDetails(agents: agents) }
    }
}

private struct AgentHeading: View {
    let agent: Specialist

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

    private var label: some View {
        Label(agent.status.capitalized, systemImage: symbol)
            .font(.caption.weight(.medium))
            .foregroundStyle(agent.status == "failed" ? Color.red : agent.active ? Color.accentColor : Color.secondary)
    }

    var body: some View {
        let name = Text(verbatim: agent.name).font(.callout.weight(.semibold))
        ViewThatFits(in: .horizontal) {
            HStack {
                name
                Spacer(minLength: 4)
                label
            }
            VStack(alignment: .leading, spacing: 4) {
                name
                label
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

private struct AgentDetails: View {
    let agents: [Specialist]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    group("Active", agents.filter(\.active))
                    group("Finished", agents.filter { !$0.active })
                }
                .padding()
            }
            .navigationTitle("Agents")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("code.agents.done")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 540, minHeight: 360, idealHeight: 580)
        .background(Color(nsColor: .windowBackgroundColor))
        #else
        .presentationDetents([.large])
        #endif
    }

    @ViewBuilder private func group(_ title: LocalizedStringKey, _ items: [Specialist]) -> some View {
        if !items.isEmpty {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ForEach(items) { agent in AgentCard(agent: agent) }
        }
    }
}

private struct AgentCard: View {
    let agent: Specialist
    @State private var showContext = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AgentHeading(agent: agent)
            if let team = agent.team, !team.isEmpty {
                Text(verbatim: team).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            Text(verbatim: agent.task)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            if let summary = agent.summary, !summary.isEmpty {
                Divider()
                Text("Result").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                CodeMessage(summary).textSelection(.enabled)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: agent.model).textSelection(.enabled)
                if let date = agent.timestamp {
                    Text(date.formatted(date: .abbreviated, time: .standard))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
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
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 16))
        .privacySensitive()
    }
}
