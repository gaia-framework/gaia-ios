import GaiaSDK
import SwiftUI

struct InsightOutlookStatus: View {
    let status: InsightOutlook.Status

    var body: some View {
        Group {
            switch status {
            case .onTrack: Label("On track", systemImage: "checkmark.circle")
            case .atRisk: Label("At risk", systemImage: "exclamationmark.triangle")
            case .behind: Label("Behind schedule", systemImage: "clock.badge.exclamationmark")
            case .uncertain: Label("More information needed", systemImage: "questionmark.circle")
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(status == .atRisk || status == .behind ? Color.orange : Color.primary)
    }
}

struct InsightOutlookView: View {
    let outlook: InsightOutlook
    let links: [InsightSituation.Link]
    let zone: TimeZone?
    let open: (String) -> Void

    // The list still needs the forecast. Here the localized timing row already shows it.
    static func detailSummary(_ summary: String, startBy: String?) -> String? {
        if startBy != nil, summary.hasPrefix("Estimated latest start ") || summary.hasPrefix("Start by ") {
            return nil
        }
        return summary
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                InsightOutlookStatus(status: outlook.status)
                if let summary = Self.detailSummary(outlook.summary, startBy: zone == nil ? nil : outlook.startBy) {
                    Text(verbatim: summary)
                }
                if !outlook.next.isEmpty {
                    Label {
                        Text(verbatim: outlook.next)
                    } icon: {
                        Image(systemName: "arrow.forward.circle").foregroundStyle(.tint)
                    }
                    .font(.subheadline.weight(.medium))
                }
            }
            .padding(.vertical, 4)
            .accessibilityIdentifier("insights.outlook")
            if let zone {
                if let start = outlook.startBy { timing("Start by", start, in: zone) }
                if let target = outlook.targetAt { timing("Target", target, in: zone) }
            } else {
                Label("Choose a supported time zone in Sources and delivery to see the plan in local time.",
                      systemImage: "exclamationmark.triangle")
                    .font(.footnote)
            }
            if !outlook.milestones.isEmpty {
                DisclosureGroup("Milestone schedule") {
                    ForEach(Array(outlook.milestones.enumerated()), id: \.offset) { index, step in
                        milestone(step, index: index)
                    }
                }
                .accessibilityIdentifier("insights.outlook.schedule")
            }
        } header: {
            Text(outlook.milestones.isEmpty ? "Outlook" : "Estimated plan")
        } footer: {
            if let zone, !outlook.milestones.isEmpty || outlook.startBy != nil || outlook.targetAt != nil {
                Text("Times in \(zone.identifier == "GMT" ? "UTC" : zone.identifier). The plan can change as evidence changes.")
            }
        }
        points("What’s known", icon: "checkmark.circle", facts: outlook.facts)
        points("Risks and assumptions", icon: "questionmark.diamond", facts: outlook.risks)
        let cited = links.filter { $0.isLinked && outlook.evidenceIds.contains($0.itemId) }
        if !cited.isEmpty {
            Section("Evidence for this plan") {
                ForEach(cited) { link in
                    Button { open(link.id) } label: {
                        Label {
                            Text(verbatim: link.title).multilineTextAlignment(.leading)
                        } icon: {
                            Image(systemName: "doc.text.magnifyingglass")
                        }
                        .frame(minHeight: 44)
                    }
                    .accessibilityHint("Open this insight and review its sources")
                    .accessibilityIdentifier("insights.outlook.evidence")
                }
            }
        }
    }

    private func time(_ value: String, in zone: TimeZone) -> String {
        guard let date = InsightClock.date(value) else { return "Time unavailable" }
        return InsightClock.display(date, in: zone)
    }

    private func interval(_ start: String, _ finish: String) -> String {
        guard let zone, let from = InsightClock.date(start), let to = InsightClock.date(finish), from <= to else {
            return "Time unavailable"
        }
        let formatter = DateIntervalFormatter()
        formatter.timeZone = zone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: from, to: to)
    }

    private func timing(_ label: String, _ value: String, in zone: TimeZone) -> some View {
        LabeledContent(label, value: time(value, in: zone)).accessibilityElement(children: .combine)
    }

    private func milestone(_ step: InsightOutlook.Milestone, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: "\(index + 1). \(step.label)").font(.subheadline.weight(.medium))
            Text(InsightEffortEditor.duration(step.minutes)).font(.footnote).foregroundStyle(.secondary)
            if let start = step.startAt, let finish = step.finishAt {
                Text(verbatim: interval(start, finish)).font(.footnote)
            } else {
                Text("No available time confirmed").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func points(_ title: String, icon: String, facts: [String]) -> some View {
        if !facts.isEmpty {
            Section(title) {
                ForEach(Array(facts.enumerated()), id: \.offset) { _, detail in
                    Label {
                        Text(verbatim: detail).font(.subheadline)
                    } icon: {
                        Image(systemName: icon).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

struct InsightFeedbackReview: View {
    let evaluation: InsightEvaluation
    let includesBehavior: Bool

    var body: some View {
        Section {
            Text(verbatim: evaluation.summary)
            DisclosureGroup {
                metric("Rated updates", evaluation.rated)
                metric("Helpful", evaluation.helpful)
                metric("Inaccurate", evaluation.inaccurate)
                metric("Poor timing", evaluation.mistimed)
                metric("Missed alerts reported", evaluation.missed)
                if includesBehavior { metric("Dismissed", evaluation.dismissed) }
                if evaluation.previousRated > 0 {
                    Text("Previous \(evaluation.days) days · \(evaluation.previousHelpful) of \(evaluation.previousRated) rated updates were helpful.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } label: {
                Label("Ratings and outcomes", systemImage: "chart.bar")
            }
            .accessibilityIdentifier("insights.evaluation")
            if !evaluation.advice.isEmpty {
                Text(verbatim: evaluation.advice).font(.subheadline)
            }
        } header: {
            Text("Feedback over \(evaluation.days) days")
        } footer: {
            Text("Based on feedback in this inbox. Unrated updates don’t tell GAIA whether it was right. Open an insight to review or change your feedback.")
        }
    }

    private func metric(_ title: String, _ count: Int) -> some View {
        LabeledContent(title, value: count.formatted())
            .monospacedDigit()
            .accessibilityElement(children: .combine)
    }
}

struct InsightEffortEditor: View {
    @Binding var minutes: Int?
    @Environment(\.dynamicTypeSize) private var typeSize

    static func duration(_ minutes: Int) -> String {
        guard InsightGoalDraft.effortRange.contains(minutes) else { return "Set effort" }
        return Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 8))
        layout {
            Menu {
                Button("Use default") { minutes = nil }
                ForEach([15, 30, 60, 120, 240, 480, 960, 2400, 4800], id: \.self) { preset in
                    Button(Self.duration(preset)) { minutes = preset }
                }
            } label: {
                Label(minutes.map(Self.duration) ?? "Default effort", systemImage: "clock")
                    .font(.subheadline).frame(minHeight: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Estimated effort")
            .accessibilityValue(minutes.map(Self.duration) ?? "Default")
            .accessibilityIdentifier("insights.goal.effort")
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            TextField("Minutes", text: Binding(get: { minutes.map(String.init) ?? "" }, set: { value in
                minutes = value.isEmpty ? nil : (Int(value) ?? 0)
            }))
            .keyboardType(.numberPad)
            .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
            .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : 90, minHeight: 44)
            .accessibilityLabel("Custom working minutes")
            .accessibilityIdentifier("insights.goal.minutes")
        }
        if let minutes, !InsightGoalDraft.effortRange.contains(minutes) {
            Text("Enter 1 to 4,800 minutes or leave this blank for the default.")
                .font(.footnote).foregroundStyle(.red)
        }
    }
}
