import GaiaSDK
import SwiftUI

private extension InsightSituation.Relation {
    var label: String {
        switch self {
        case .relatesTo: "Update relates to goal"
        case .dependsOn: "Goal depends on update"
        case .blocks: "Update blocks goal"
        case .supports: "Update supports goal"
        case .verifies: "Update verifies a result"
        case .supersedes: "Update replaces a result"
        case .fulfills: "Update fulfills a commitment"
        }
    }
}

struct InsightSituationRow: View {
    let situation: InsightSituation

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: situation.title).font(.headline)
            if let outlook = situation.outlook {
                InsightOutlookStatus(status: outlook.status)
                Text(verbatim: outlook.summary).font(.subheadline).lineLimit(3)
            } else {
                Text(verbatim: situation.summary).font(.subheadline).lineLimit(3)
            }
            if situation.links.contains(where: { $0.needsReview == true }) {
                Label("Review changed links", systemImage: "exclamationmark.triangle")
                    .font(.footnote.weight(.medium)).foregroundStyle(.tint)
            } else if situation.links.contains(where: { $0.relationship == .suggested }) {
                Label("Review possible links", systemImage: "questionmark.circle")
                    .font(.footnote.weight(.medium)).foregroundStyle(.tint)
            }
            Text("Updated \(InsightClock.display(situation.updatedAt))")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}

/// Keep the route keyed to the goal. All evidence and actions come from the
/// current authorized response, even after a remote edit or source removal.
struct InsightSituationView: View {
    let services: ServiceBundle
    @ObservedObject var model: InsightContinuityModel
    let id: String

    @Environment(\.scenePhase) private var phase
    @State private var selected: String?
    @State private var exclusion: Exclusion?

    private struct Exclusion {
        let link: InsightSituation.Link
        let revision: Int
    }

    private var situation: InsightSituation? {
        guard phase == .active, model.isCurrent else { return nil }
        return model.page?.situations.first { $0.id == id }
    }

    private var evidence: Set<String> {
        Set(situation?.links.map(\.id) ?? [])
    }

    var body: some View {
        InsightListPane(services: services, scope: model.scope, selected: $selected, hasRows: !evidence.isEmpty) {
            List {
                if let situation, let page = model.page {
                    if let notice = model.notice { Text(notice).foregroundStyle(.secondary) }
                    overview(situation)
                    if let outlook = situation.outlook {
                        InsightOutlookView(outlook: outlook, links: situation.links,
                                           zone: model.planningZone) {
                            selected = $0
                        }
                    }
                    if page.contextualPlanning == true, let goal = page.goals.first(where: { $0.id == id && $0.isPlannable }) {
                        InsightPlanningButton(model: model, api: services.insights, page: page, goal: goal) { selected = $0 }
                    }
                    links(situation, revision: page.revision)
                    if !situation.history.isEmpty { history(situation.history) }
                } else if model.busy {
                    ProgressView("Checking this situation…")
                } else if phase == .active {
                    Text(model.error ?? "This situation is no longer available in this inbox.")
                    Button("Check again") { Task { await model.load() } }
                }
            }
            .gaiaReadableListContent()
            .disabled(model.busy)
            .refreshable { if !model.busy { await model.load() } }
        }
        .navigationTitle("Situation")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .toolbar {
            if model.busy && situation != nil {
                ToolbarItem(placement: .primaryAction) { ProgressView() }
            }
        }
        .alert("Exclude this update?", isPresented: Binding(
            get: { exclusion != nil }, set: { if !$0 { exclusion = nil } }
        ), presenting: exclusion) { pending in
            Button("Exclude", role: .destructive) {
                change(pending.link, .exclude, revision: pending.revision)
            }
            Button(dismissing: "Cancel", role: .cancel)
        } message: { pending in
            Text("“\(pending.link.title)” stays in your inbox. GAIA will leave it out of this situation until you restore it in Manage links.")
        }
        .onChange(of: model.page?.revision) { exclusion = nil }
        .onChange(of: evidence) {
            if let selected, !evidence.contains(selected) { self.selected = nil }
            if let exclusion, !evidence.contains(exclusion.link.id) { self.exclusion = nil }
        }
        .modifier(InsightContinuityRefresh(model: model, clear: clear))
    }

    private func clear() {
        selected = nil
        exclusion = nil
        model.clear()
    }

    @ViewBuilder private func overview(_ value: InsightSituation) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: value.title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text(verbatim: value.summary)
                Text("Updated \(InsightClock.display(value.updatedAt))").font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.vertical, 5)
            if value.outlook == nil, let plan = value.plan, !plan.isEmpty {
                note("Current plan", text: plan, icon: "calendar.badge.clock")
            }
            if let findings = value.investigation, !findings.isEmpty {
                note("Investigation", text: findings, icon: "doc.text.magnifyingglass")
            }
        }
    }

    private func note(_ label: String, text: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(label, systemImage: icon).font(.subheadline.weight(.semibold))
            Text(verbatim: text).font(.subheadline)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private func links(_ value: InsightSituation, revision: Int) -> some View {
        let linked = value.links.filter(\.isLinked)
        let suggested = value.links.filter { $0.relationship == .suggested }
        let other = value.links.filter { $0.relationship == .available || $0.relationship == .excluded }
        if !linked.isEmpty {
            Section("Linked updates") {
                ForEach(linked) { linkRow($0, revision: revision) }
            }
        }
        if !suggested.isEmpty {
            Section("Possible links") {
                ForEach(suggested) { linkRow($0, revision: revision) }
            }
        }
        if !other.isEmpty {
            Section {
                DisclosureGroup {
                    ForEach(other) { linkRow($0, revision: revision) }
                } label: {
                    let excluded = other.filter { $0.relationship == .excluded }.count
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Manage links")
                            Text("\(other.count - excluded) available · \(excluded) excluded")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3)
                    } icon: {
                        Image(systemName: "link.badge.plus")
                    }
                }
                .accessibilityIdentifier("insights.situation.manage")
            }
        }
        if value.links.isEmpty {
            Section("Linked updates") {
                Text("No updates are available to link in this inbox.").foregroundStyle(.secondary)
            }
        }
    }

    private func linkRow(_ link: InsightSituation.Link, revision: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            status(link.relationship).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            Button { selected = link.id } label: {
                HStack {
                    Text(verbatim: link.title)
                        .foregroundStyle(Color(uiColor: .label))
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.forward").font(.footnote).accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityHint("Review evidence for this update")
            .accessibilityIdentifier("insights.situation.evidence")
            if let raw = link.relation, let relation = InsightSituation.Relation(rawValue: raw) {
                Text(relation.label).font(.subheadline.weight(.medium))
            }
            if link.needsReview == true {
                Label("This update changed. Review the evidence before confirming the link again.",
                      systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !link.reason.isEmpty && link.relationship != .confirmed && link.needsReview != true {
                Text(verbatim: link.reason).font(.subheadline).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 24) { actions(link, revision: revision) }
                VStack(alignment: .leading) { actions(link, revision: revision) }
            }
        }
        .buttonStyle(.borderless)
        .padding(.top, 5)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func status(_ relationship: InsightSituation.Relationship) -> some View {
        switch relationship {
        case .verified: Label("Verified connection", systemImage: "checkmark.seal")
        case .confirmed: Label("Confirmed by you", systemImage: "person.crop.circle.badge.checkmark")
        case .suggested: Label("Suggested by GAIA", systemImage: "questionmark.circle")
        case .available: Label("Available to link", systemImage: "link")
        case .excluded: Label("Excluded", systemImage: "minus.circle")
        }
    }

    @ViewBuilder private func actions(_ link: InsightSituation.Link, revision: Int) -> some View {
        if link.canRelate, let itemRevision = link.itemRevision {
            Menu {
                Section("Confirm how this update relates to the goal") {
                    ForEach(InsightSituation.Relation.allCases, id: \.rawValue) { relation in
                        Button {
                            let action = InsightContinuityChange.relate(id: id, itemId: link.id,
                                                                        relation: relation, itemRevision: itemRevision)
                            Task { await model.submit(action, revision: revision) }
                        } label: {
                            if link.relation == relation.rawValue {
                                Label(relation.label, systemImage: "checkmark")
                            } else {
                                Text(relation.label)
                            }
                        }
                    }
                }
            } label: {
                Label(link.isLinked ? "Review link" : "Link update", systemImage: "link")
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("insights.situation.confirm")
        } else if link.allows(.confirm) {
            Button { change(link, .confirm, revision: revision) } label: {
                Label(link.relationship == .available ? "Link update" : "Confirm link", systemImage: "link")
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("insights.situation.confirm")
        }
        if link.allows(.exclude) {
            Button(role: .destructive) { exclusion = .init(link: link, revision: revision) } label: {
                Label("Exclude", systemImage: "minus.circle").frame(minHeight: 44)
                    .foregroundStyle(.red)
            }
            .accessibilityIdentifier("insights.situation.exclude")
        }
        if link.allows(.restore) {
            Button { change(link, .restore, revision: revision) } label: {
                Label("Restore", systemImage: "arrow.uturn.backward").frame(minHeight: 44)
            }
            .accessibilityIdentifier("insights.situation.restore")
        }
    }

    private func change(_ link: InsightSituation.Link, _ decision: InsightSituation.Decision, revision: Int) {
        Task { await model.submit(.situationLink(id: id, itemId: link.id, decision: decision), revision: revision) }
    }

    private func history(_ events: [InsightSituation.Event]) -> some View {
        Section {
            DisclosureGroup {
                ForEach(Array(events.enumerated()), id: \.offset) { _, event in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(InsightClock.display(event.at)).font(.footnote).foregroundStyle(.secondary)
                        Text(verbatim: event.detail).font(.subheadline)
                    }
                    .padding(.vertical, 3)
                    .accessibilityElement(children: .combine)
                }
            } label: {
                Label("Change history", systemImage: "clock.arrow.circlepath")
            }
            .accessibilityIdentifier("insights.situation.history")
        }
    }
}
