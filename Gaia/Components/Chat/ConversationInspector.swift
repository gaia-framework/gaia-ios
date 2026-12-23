import GaiaSDK
import SwiftUI

/// Keep only opaque cursors, never a cache of inspected conversations.
struct InspectionPages {
    enum Request: Equatable { case refresh, older, newer }

    private var cursors: [String] = []
    var number: Int { cursors.count + 1 }
    var before: String? { cursors.last }

    func canGoBack(to cursor: String?) -> Bool {
        guard let cursor else { return false }
        return !cursor.isEmpty && !cursors.contains(cursor)
    }

    func target(_ request: Request, next: String?) -> Self? {
        var result = self
        switch request {
        case .refresh:
            break
        case .older:
            guard let next, canGoBack(to: next) else { return nil }
            result.cursors.append(next)
        case .newer:
            guard result.cursors.popLast() != nil else { return nil }
        }
        return result
    }
}

struct ConversationInspector: View {
    let conversationId: String
    let scope: RunAccountScope
    let client: RunsClient
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var pages = InspectionPages()
    @State private var pending: InspectionPages.Request? = .refresh
    @State private var retry: InspectionPages.Request?
    @State private var page: ConversationInspection?

    var body: some View {
        Group {
            if let page, scope.current {
                GeometryReader { geometry in
                    let wide = geometry.size.width >= 740 && !typeSize.isAccessibilitySize
                    HStack(spacing: 0) {
                        if wide {
                            List { overview(page) }
                                .frame(width: min(375, geometry.size.width * 0.43))
                            Divider()
                        }
                        List {
                            if !wide { overview(page) }
                            turns(page)
                        }
                    }
                }
                .id(pages.number)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if pages.number > 1 || pages.canGoBack(to: page.nextBefore) {
                        pagination(page)
                    }
                }
            } else if retry != nil {
                ContentUnavailableView {
                    Label("Inspection unavailable", systemImage: "chart.bar.xaxis")
                } description: {
                    Text("Check your connection and whether this conversation is still available.")
                } actions: {
                    Button("Try again") { pending = .refresh }
                        .buttonStyle(.bordered)
                }
            } else {
                ProgressView("Loading turns…")
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let retry, page != nil {
                HStack {
                    Text("Couldn’t load turns. Showing the previous page.")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Retry") { pending = retry }
                }
                .padding()
                .background(.bar)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if pending == nil {
                    Button("Refresh", systemImage: "arrow.clockwise") { pending = .refresh }
                } else {
                    ProgressView().accessibilityLabel("Updating conversation")
                }
            }
        }
        .task(id: pending) {
            if let pending { await load(pending) }
        }
    }

    private func load(_ request: InspectionPages.Request) async {
        guard scope.current else { return }
        retry = nil
        defer {
            if !Task.isCancelled && pending == request { pending = nil }
        }
        guard let target = pages.target(request, next: page?.nextBefore) else { return }
        do {
            let snapshot = try await client.getConversationInspection(conversationId, before: target.before)
            guard scope.current, !Task.isCancelled else { return }
            pages = target
            page = snapshot
        } catch {
            guard scope.current, !Task.isCancelled else { return }
            retry = request
        }
    }

    private func pagination(_ page: ConversationInspection) -> some View {
        HStack {
            Button { pending = .newer } label: {
                Label("Newer", systemImage: "chevron.backward")
            }
            .disabled(pages.number == 1)
            Spacer()
            Text("Page \(pages.number)").font(.subheadline).monospacedDigit()
            Spacer()
            Button { pending = .older } label: {
                Label("Older", systemImage: "chevron.forward")
            }
            .disabled(!pages.canGoBack(to: page.nextBefore))
        }
        .buttonStyle(.bordered)
        .disabled(pending != nil)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    @ViewBuilder private func overview(_ snapshot: ConversationInspection) -> some View {
        Section {
            if snapshot.partial {
                Label("Some records are missing. Totals may be incomplete.", systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
            }
            if !snapshot.turns.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 14) {
                    GridRow {
                        metric("Turns", snapshot.turns.count)
                        metric("Tool requests", snapshot.toolCalls)
                    }
                    GridRow {
                        metric("Model switches", snapshot.modelSwitches)
                        metric("Child runs", snapshot.childRuns)
                    }
                }
                .padding(.vertical, 6)
                VStack(alignment: .leading, spacing: 4) {
                    TokenSummary(usage: snapshot.usage)
                    CostSummary(usage: snapshot.usage)
                }
                DisclosureGroup("Usage and cost") {
                    UsageDetail(usage: snapshot.usage)
                }
                if snapshot.childRuns > 0 {
                    DisclosureGroup("Included child usage") {
                        UsageDetail(usage: snapshot.childUsage)
                    }
                }
            }
        } header: {
            Text("This page")
        } footer: {
            if !snapshot.turns.isEmpty {
                Text("Totals cover these turns and include their child runs once. Tool requests can include declined calls.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        let teams = snapshot.turns.filter { $0.team != nil }
        if !teams.isEmpty {
            Section("Agent teams") {
                DisclosureGroup("Team turns · \(teams.count)") {
                    ForEach(teams) { turn in
                        if let team = turn.team {
                            NavigationLink(value: InspectionTurnDestination(runId: turn.runId)) {
                                VStack(alignment: .leading, spacing: 4) {
                                    if let start = RunStatusPresentation.timestamp(turn.createdAt) {
                                        Text(start.formatted(date: .abbreviated, time: .standard))
                                    }
                                    TeamTurnLabel(team: team)
                                }
                            }
                            .accessibilityHint("Inspect team tasks and workers")
                            .disabled(pending != nil)
                        }
                    }
                }
            }
        }

        if !snapshot.models.isEmpty {
            Section {
                DisclosureGroup("Usage by model") {
                    ForEach(snapshot.models.indices, id: \.self) { index in
                        let model = snapshot.models[index]
                        DisclosureGroup(model.model ?? "Model unavailable") {
                            UsageDetail(usage: model.usage)
                        }
                    }
                }
            }
        }
    }

    private func metric(_ label: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value.formatted()).font(.title2.weight(.semibold)).monospacedDigit()
            Text(label).font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func turns(_ snapshot: ConversationInspection) -> some View {
        if snapshot.turns.isEmpty {
            ContentUnavailableView("No retained turns", systemImage: "bubble.left.and.bubble.right")
        } else {
            Section("Turns · Newest first") {
                ForEach(snapshot.turns) { turn in
                    NavigationLink(value: InspectionTurnDestination(runId: turn.runId)) {
                        InspectionTurnRow(turn: turn)
                    }
                    .accessibilityHint("Inspect run")
                    .disabled(pending != nil)
                }
            }
        }
    }
}

private struct InspectionTurnRow: View {
    let turn: ConversationInspection.Turn

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(turn.model ?? "Model unavailable").font(.headline)
            RunBadge(status: turn.status)
            if let team = turn.team { TeamTurnLabel(team: team) }
            if let created = RunStatusPresentation.timestamp(turn.createdAt) {
                let elapsed = InspectionTime.between(turn.createdAt, turn.completedAt)
                Text([created.formatted(date: .abbreviated, time: .standard), elapsed.map(InspectionTime.format)]
                    .compactMap { $0 }.joined(separator: " · "))
                    .monospacedDigit()
            }
            TokenSummary(usage: turn.usage)
            CostSummary(usage: turn.usage)
            if let context = turn.inputContextTokens {
                Text("First measured context · \(context.formatted()) tokens")
            }
            if let history = turn.historyMessages {
                Text("History messages · \(history.formatted())")
            }
            if turn.toolCalls > 0 || turn.childRuns > 0 {
                Text("Tool requests · \(turn.toolCalls)    Child runs · \(turn.childRuns)")
            }
        }
        .font(.subheadline)
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}

private struct TeamTurnLabel: View {
    let team: TeamTurnSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label("Agent team · \(inspectionLabel(team.status))", systemImage: "person.3.fill")
                .font(.subheadline.weight(.medium))
            Text("\(team.accepted) of \(team.tasks) accepted · \(teamAttemptCount(team.attempts))")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct CostSummary: View {
    let usage: RunInspection.Usage

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let reported = usage.reportedCostMicroUnits {
                Text("Reported · \(reported.formatted()) micro-units")
            }
            if let estimated = usage.estimatedCostMicroUnits {
                Text("Estimated · \(estimated.formatted()) micro-units")
            }
            if let count = usage.unpriced, count > 0 {
                Text("Unpriced reservations · \(count)")
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
}

struct InspectionVersions: View {
    let versions: RunInspection.Versions

    var body: some View {
        Section {
            DisclosureGroup("Versions") {
                revision("Instructions", versions.instructions)
                revision("Tools", versions.tools)
                revision("Settings", versions.settings)
                revision("Agent", versions.agent)
                revision("Release", versions.release)
            }
        } footer: {
            Text("Revisions recorded when the run started. Compare them between runs to see what changed.")
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func revision(_ name: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            LabeledContent(name) {
                Text(verbatim: value).font(.footnote.monospaced()).textSelection(.enabled)
            }
        }
    }
}
