import GaiaSDK
import SwiftUI

struct InsightReviewView: View {
    @EnvironmentObject private var session: AppSessionStore
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @StateObject private var model: InsightReviewModel
    @State private var selected: String?
    private let services: ServiceBundle
    private let destination: String

    init(services: ServiceBundle, kind: InsightReviewKind, scope: InsightScope, destination: String) {
        self.services = services
        self.destination = destination
        _model = StateObject(wrappedValue: .init(api: services.insights, scope: scope, kind: kind))
    }

    var body: some View {
        Group {
            if phase == .active && model.isCurrent {
                switch model.kind {
                case .catchUp:
                    InsightListPane(services: services, scope: model.scope, selected: $selected,
                                    hasRows: model.batch?.items.isEmpty == false) {
                        List {
                            header
                            if let page = model.batch { catchUp(page) }
                        }
                        .gaiaReadableListContent()
                        .refreshable { if !model.busy { await model.load() } }
                    }
                case .quiet:
                    quiet
                }
            }
        }
        .navigationTitle(model.kind.title)
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .onChange(of: phase) { if phase != .active { model.clear() } }
        .onChange(of: model.batch?.items.map(\.id)) {
            if let selected, let page = model.batch, !page.items.contains(where: { $0.id == selected }) {
                self.selected = nil
            }
        }
        .onChange(of: session.insightReviewRefreshID) {
            guard model.kind == .catchUp, phase == .active, !model.acknowledging else { return }
            Task { await model.load() }
        }
        .task(id: Refresh(phase: phase, changed: session.insightsRefreshID)) {
            guard phase == .active else { return }
            model.clear()
            await model.load()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard !model.busy, model.status?.reviewEnabled == true else { continue }
                if model.kind == .catchUp || model.saved == model.draft { await model.load() }
            }
        }
    }

    private struct Refresh: Equatable {
        let phase: ScenePhase
        let changed: UUID
    }

    @ViewBuilder private var header: some View {
        if let error = model.error {
            Section {
                Label(error, systemImage: "exclamationmark.circle")
                Button("Try again") { Task { await model.load() } }
            }
        } else if model.busy && model.batch == nil && model.report == nil {
            ProgressView("Checking updates…")
        }
        if let notice = model.notice {
            Text(notice).font(.subheadline).accessibilityIdentifier("insights.review.notice").id("notice")
        }
    }

    @ViewBuilder private func catchUp(_ page: InsightCatchUp) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 7) {
                Label(destination, systemImage: "person.crop.circle").font(.subheadline.weight(.medium))
                if let lastVisit = page.lastVisitAt {
                    Text("New or changed since \(InsightClock.display(lastVisit))")
                } else {
                    Text("Your first review includes current updates in this inbox.")
                }
                Text("Checked \(InsightClock.display(page.asOf))").font(.footnote).foregroundStyle(.secondary)
                if page.remaining > 0 {
                    Text("\(page.remaining) more after this batch").font(.footnote.weight(.medium))
                }
            }
            .padding(.vertical, 4)
        }
        if page.items.isEmpty {
            GaiaListEmptyState(title: "You’re caught up", icon: "checkmark.circle",
                               description: "Nothing new or changed here. Your inbox is still available.")
                .accessibilityIdentifier("insights.catchUp.empty")
        } else {
            ForEach(InsightReviewGroup.allCases, id: \.self) { group in
                let items = page.items.filter { InsightReviewGroup($0) == group }
                if !items.isEmpty {
                    Section {
                        ForEach(items) { item in InsightRow(item: item, selected: $selected) }
                    } header: {
                        Text("\(group.rawValue) (\(items.count))")
                    }
                }
            }
            Section {
                Button {
                    Task { await model.acknowledge(page) }
                } label: {
                    Label("Mark updates reviewed", systemImage: "checkmark.circle")
                }
                .disabled(!model.canReview)
                .accessibilityIdentifier("insights.catchUp.review")
                if model.acknowledging { ProgressView("Marking reviewed…") }
            } footer: {
                Text("Only this batch is marked reviewed. Your inbox and unread marks stay the same.")
            }
        }
    }

    private var quiet: some View {
        ScrollViewReader { scroll in
            List {
                header
                if let report = model.report {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(destination, systemImage: "person.crop.circle")
                                .font(.subheadline.weight(.medium))
                            Text("Checked \(InsightClock.display(report.asOf))")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3)
                        .id("summary")
                        summary(report)
                    }
                    if let current = model.draft {
                        let draft = Binding(get: { model.draft ?? current }, set: { model.draft = $0 })
                        simulator(draft, scroll: scroll)
                    } else if !model.busy {
                        Section {
                            Label("Couldn’t load your delivery settings for the preview.", systemImage: "exclamationmark.circle")
                            Button("Try again", systemImage: "arrow.clockwise") { Task { await model.load() } }
                        }
                    }
                }
            }
            .gaiaReadableListContent()
            .refreshable { if !model.busy { await model.load() } }
            .onChange(of: model.notice) { _, notice in
                guard let notice else { return }
                scroll.scrollTo("notice", anchor: .top)
                AccessibilityNotification.Announcement(notice).post()
            }
        }
    }

    @ViewBuilder private func summary(_ report: InsightQuietReport) -> some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Updates that could interrupt now").font(.headline)
                    Text("Current \(report.eligible)")
                    if let preview = model.comparison {
                        Text("Preview \(preview.eligible)").foregroundStyle(Color.gaiaAccentBlue)
                            .accessibilityIdentifier("insights.quiet.result")
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 16) {
                    eligibility("Current", count: report.eligible, preview: false)
                    if let preview = model.comparison {
                        eligibility("Preview", count: preview.eligible, preview: true)
                            .accessibilityIdentifier("insights.quiet.result")
                    }
                }
            }
        }
        .id("comparison")
        if let preview = model.comparison {
            Text("Preview only. Your saved settings and past alerts are unchanged.")
                .font(.footnote).foregroundStyle(.secondary)
                .accessibilityIdentifier("insights.quiet.explanation")
            let added = preview.reasons.filter { proposed in
                !report.reasons.contains { $0.code == proposed.code && $0.count == proposed.count }
            }
            let removed = report.reasons.filter { current in !preview.reasons.contains { $0.code == current.code } }
            if added.isEmpty && removed.isEmpty {
                Text("The same reasons still apply.").font(.subheadline)
            } else {
                if !added.isEmpty { reasons("New or changed reasons", added) }
                if !removed.isEmpty { reasons("No longer applies", removed) }
            }
        }
        reasons("Current reasons", report.reasons)
    }

    private func eligibility(_ title: String, count: Int, preview: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            Text(count, format: .number).font(.largeTitle.bold()).monospacedDigit()
                .foregroundStyle(preview ? Color.gaiaAccentBlue : .primary)
            Text(count == 1 ? "update could interrupt now" : "updates could interrupt now").font(.subheadline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }

    private func reasons(_ title: String, _ reasons: [InsightQuietReport.Reason]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            if reasons.isEmpty {
                Text("GAIA reported no reasons to hold alerts.").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(Array(reasons.enumerated()), id: \.offset) { _, reason in
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: reasonIcon(reason.code)).foregroundStyle(Color.gaiaAccentBlue)
                        .frame(width: 24).accessibilityHidden(true)
                    Text(reason.label).fixedSize(horizontal: false, vertical: true)
                    if reason.count > 0 {
                        Spacer(minLength: 8)
                        Text(reason.count, format: .number).monospacedDigit().foregroundStyle(.secondary)
                            .accessibilityLabel(reason.count == 1 ? "1 update" : "\(reason.count) updates")
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 5)
    }

    private func reasonIcon(_ code: String) -> String {
        switch code {
        case "quiet": "moon"
        case "budget": "gauge.with.dots.needle.67percent"
        case "voice": "waveform"
        case "private", "access": "lock"
        case "snoozed", "cooldown", "timing": "clock"
        case "sent", "read", "covered": "checkmark.circle"
        case "imported", "suggestion", "category": "tray"
        case "off", "channel", "operator", "muted": "bell.slash"
        default: "info.circle"
        }
    }

    @ViewBuilder private func simulator(_ draft: Binding<InsightDeliveryDraft>, scroll: ScrollViewProxy) -> some View {
        let ceiling = model.status?.alertLimit ?? 100
        Section {
            if ceiling > 0 {
                Button(draft.wrappedValue.dailyLimit == 0 ? "Try one alert per day" : "Try inbox only") {
                    draft.dailyLimit.wrappedValue = draft.wrappedValue.dailyLimit == 0 ? 1 : 0
                }
                .accessibilityIdentifier("insights.quiet.preset")
            }
            Stepper("Daily interruption limit: \(draft.wrappedValue.dailyLimit)", value: draft.dailyLimit, in: 0...ceiling)
                .disabled(ceiling == 0)
                .accessibilityIdentifier("insights.quiet.limit")
            DisclosureGroup("Quiet hours and delivery") {
                Picker("Initiative", selection: draft.level) {
                    Text("Briefing only").tag("minimal")
                    Text("Balanced").tag("balanced")
                    Text("Proactive").tag("proactive")
                    Text("Custom").tag("custom")
                }
                Text(model.timeZone).font(.footnote).foregroundStyle(.secondary)
                InsightClock.picker("Quiet from", value: draft.quietStart)
                InsightClock.picker("Until", value: draft.quietEnd)
                Toggle("In-app alerts", isOn: draft.toast)
                Toggle("Push notifications", isOn: draft.push)
                Toggle("Voice offers", isOn: draft.voice)
            }
            Button {
                Task {
                    await model.compare()
                    if model.comparison != nil {
                        scroll.scrollTo(typeSize.isAccessibilitySize ? "comparison" : "summary", anchor: .top)
                    }
                }
            } label: {
                Label("Preview changes", systemImage: "eye")
            }
            .accessibilityIdentifier("insights.quiet.compare")
            .disabled(!model.canCompare)
            if model.busy {
                ProgressView("Checking…")
            } else if model.draft != model.saved {
                Button("Reset preview") { model.draft = model.saved }
            }
        } header: {
            Text("Try different settings")
        } footer: {
            Text("Compare what could interrupt you right now. This won’t save settings, grant permission or replay alerts.")
        }
        .disabled(model.busy)
    }
}
