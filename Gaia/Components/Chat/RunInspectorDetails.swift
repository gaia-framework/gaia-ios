import GaiaSDK
import SwiftUI

func inspectionLabel(_ raw: String) -> String {
    let words = raw.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
        .replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
    return words.prefix(1).uppercased() + words.dropFirst()
}

func countLabel(_ value: Int?) -> String { value?.formatted() ?? "—" }

enum InspectionTime {
    static func between(_ start: String, _ end: String?) -> Double? {
        guard let start = RunStatusPresentation.timestamp(start),
              let end = RunStatusPresentation.timestamp(end), end >= start else { return nil }
        return end.timeIntervalSince(start) * 1_000
    }

    static func format(_ milliseconds: Double) -> String {
        if milliseconds < 1_000 {
            return milliseconds.formatted(.number.precision(.fractionLength(0...1))) + " ms"
        }
        return (milliseconds / 1_000).formatted(.number.precision(.fractionLength(0...2))) + " s"
    }

    /// Intersecting waits count once. They need not mean all work was blocked.
    static func approvalWait(_ run: RunInspection) -> Double? {
        guard !run.gaps.contains("records_limited"),
              let start = RunStatusPresentation.timestamp(run.createdAt),
              let end = RunStatusPresentation.timestamp(run.completedAt) else { return nil }
        var intervals: [DateInterval] = []
        for event in run.timeline where event.kind == "approval" {
            guard let at = RunStatusPresentation.timestamp(event.at),
                  let until = RunStatusPresentation.timestamp(event.decidedAt),
                  at >= start, until >= at, until <= end else { return nil }
            intervals.append(DateInterval(start: at, end: until))
        }
        guard !intervals.isEmpty else { return nil }

        var cursor = start
        var elapsed: TimeInterval = 0
        for interval in intervals.sorted(by: { $0.start < $1.start }) where interval.end > cursor {
            elapsed += interval.end.timeIntervalSince(max(cursor, interval.start))
            cursor = interval.end
        }
        return elapsed > 0 ? elapsed * 1_000 : nil
    }
}

struct InspectionBranch: Identifiable {
    let node: RunInspection.Node
    let depth: Int
    var id: String { node.runId }

    /// Retained descendants may be out of order or missing their parent.
    static func ordered(_ nodes: [RunInspection.Node]) -> [Self] {
        let ids = Set(nodes.map(\.id))
        let children = Dictionary(grouping: nodes, by: \.parentRunId)
        let roots = nodes.filter { !ids.contains($0.parentRunId ?? "") }
        var visited = Set<String>()
        var result: [Self] = []

        for root in roots + nodes where !visited.contains(root.id) {
            var stack = [Self(node: root, depth: 0)]
            while let current = stack.popLast() {
                guard visited.insert(current.id).inserted else { continue }
                result.append(current)
                for child in (children[current.id] ?? []).reversed() {
                    stack.append(Self(node: child, depth: current.depth + 1))
                }
            }
        }
        return result
    }

    func label(assignment: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let assignment { Text(assignment).font(.subheadline.weight(.semibold)) }
            Label(node.model ?? (depth == 0 ? "Run" : "Subagent"), systemImage: depth == 0 ? "point.topleft.down.to.point.bottomright.curvepath" : "arrow.turn.down.right")
                .font(.subheadline.weight(.medium))
            RunBadge(status: node.status)
            TokenSummary(usage: node.usage)
            if let cost = node.usage.reportedCostMicroUnits {
                Text("\(cost.formatted()) micro-units reported").font(.caption)
            }
            if let estimate = node.usage.estimatedCostMicroUnits {
                Text("\(estimate.formatted()) micro-units estimated").font(.caption)
            }
            if let unpriced = node.usage.unpriced, unpriced > 0 {
                Text("Unpriced reservations · \(unpriced)").font(.caption)
            }
            if let duration = InspectionTime.between(node.createdAt, node.completedAt) {
                Text(InspectionTime.format(duration)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, CGFloat(min(depth, 4) * 12))
        .accessibilityElement(children: .combine)
    }
}

struct RunBadge: View {
    let status: String
    private var icon: String {
        switch status {
        case "failed", "denied", "rejected": "xmark.circle"
        case "completed", "approved", "success": "checkmark.circle"
        case "cancelled": "minus.circle"
        default: "clock"
        }
    }

    var body: some View {
        Label(inspectionLabel(status), systemImage: icon)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(icon == "xmark.circle" ? Color.red : Color.primary)
    }
}

struct TokenSummary: View {
    let usage: RunInspection.Usage

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(countLabel(usage.inputTokens)) input · \(countLabel(usage.outputTokens)) output tokens")
                .monospacedDigit()
            if let missing = usage.missingTokenReports, missing > 0 {
                Text("Partial counts").font(.caption.weight(.medium))
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
}

struct UsageDetail: View {
    let usage: RunInspection.Usage

    var body: some View {
        if let missing = usage.missingTokenReports, missing > 0 {
            Text("Partial totals · \(missing) incomplete token reports").font(.footnote)
        }
        if let reservations = usage.reservations { LabeledContent("Reservations", value: reservations.formatted()) }
        LabeledContent("Input tokens", value: countLabel(usage.inputTokens))
        LabeledContent("Output tokens", value: countLabel(usage.outputTokens))
        LabeledContent("Cached input", value: countLabel(usage.cachedInputTokens))
        LabeledContent("Reasoning output", value: countLabel(usage.reasoningOutputTokens))
        LabeledContent("Reported cost", value: countLabel(usage.reportedCostMicroUnits))
        LabeledContent("Estimated cost", value: countLabel(usage.estimatedCostMicroUnits))
        if let unpriced = usage.unpriced, unpriced > 0 {
            LabeledContent("Unpriced reservations", value: unpriced.formatted())
        }
        Text("Costs in micro-units. A dash means the value is unavailable.")
            .foregroundStyle(.secondary).font(.footnote)
    }
}

struct InspectionEventRow: View {
    let event: RunInspection.Event
    let runId: String

    var body: some View {
        if event.kind == "subagent", let child = event.runId, child != runId {
            NavigationLink(value: child) { label }.accessibilityHint("Inspect subagent")
        } else if let usage = event.usage {
            DisclosureGroup {
                if let held = event.reservedCostMicroUnits {
                    LabeledContent("Reserved micro-units", value: held.formatted())
                }
                UsageDetail(usage: usage)
            } label: { label }
        } else {
            label
        }
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(event.name ?? inspectionLabel(event.state ?? event.kind)).font(.subheadline.weight(.medium))
            let timestamp = RunStatusPresentation.timestamp(event.at)?.formatted(date: .omitted, time: .standard)
            let wait = InspectionTime.between(event.at, event.decidedAt ?? event.completedAt)
            Text([timestamp, event.status.map(inspectionLabel), wait.map(InspectionTime.format)]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

struct OperationWaterfall: View {
    struct Interval: Identifiable {
        let id: Int
        let operation: RunInspection.Operation
        let start: Double?
    }

    let diagnostics: RunInspection.Diagnostics
    let intervals: [Interval]
    let scale: Double

    init(run: RunInspection, diagnostics: RunInspection.Diagnostics) {
        self.diagnostics = diagnostics
        let dates = diagnostics.operations.map { RunStatusPresentation.timestamp($0.at) }
        let start = (dates.compactMap { $0 } + [RunStatusPresentation.timestamp(run.createdAt)].compactMap { $0 }).min()
        intervals = diagnostics.operations.enumerated().map {
            Interval(id: $0.offset, operation: $0.element, start: Self.offset(dates[$0.offset], from: start))
        }
        let finish = intervals.compactMap { item in item.start.map { $0 + (item.operation.durationMs ?? 0) } }.max() ?? 0
        scale = max(1, finish, Self.offset(RunStatusPresentation.timestamp(run.completedAt), from: start) ?? 0)
    }

    private static func offset(_ date: Date?, from start: Date?) -> Double? {
        guard let start, let date, date >= start else { return nil }
        return date.timeIntervalSince(start) * 1_000
    }

    var body: some View {
        if !intervals.isEmpty || diagnostics.truncated {
            Section {
                DisclosureGroup("Execution waterfall") {
                    if diagnostics.truncated { Text("Only a portion of the operations was retained.").font(.footnote) }
                    ForEach(intervals) { interval in
                        DisclosureGroup {
                            details(interval)
                        } label: {
                            bar(interval)
                        }
                    }
                }
            } footer: {
                Text("Bars show timing. Operations can overlap.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func bar(_ item: Interval) -> some View {
        let operation = item.operation
        return VStack(alignment: .leading, spacing: 6) {
            Text(operation.name ?? inspectionLabel(operation.kind)).font(.subheadline.weight(.medium))
            Text([inspectionLabel(operation.status), operation.durationMs.map(InspectionTime.format)]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            if let start = item.start, let duration = operation.durationMs, duration >= 0 {
                GeometryReader { geo in
                    Capsule().fill(.quaternary)
                    Capsule().fill(operation.status == "failed" ? Color.red : Color.accentColor)
                        .frame(width: max(2, geo.size.width * duration / scale))
                        .offset(x: min(max(0, geo.size.width - 2), geo.size.width * start / scale))
                }.frame(height: 6).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder private func details(_ item: Interval) -> some View {
        let op = item.operation
        LabeledContent("Stage", value: inspectionLabel(op.kind))
        if let at = item.start { LabeledContent("From start", value: InspectionTime.format(at)) }
        if let name = op.provider { LabeledContent("Provider", value: name) }
        if let model = op.model { LabeledContent("Model", value: model) }
        if let status = op.httpStatus { LabeledContent("HTTP status", value: String(status)) }
        if let retries = op.retries { LabeledContent("Retries", value: retries.formatted()) }
        if let wait = op.waitMs { LabeledContent("Retry wait", value: InspectionTime.format(Double(wait))) }
        if let reason = op.reason { LabeledContent("Reason", value: inspectionLabel(reason)) }
        if let count = op.inputTokens { LabeledContent("Input tokens", value: count.formatted()) }
        if let count = op.outputTokens { LabeledContent("Output tokens", value: count.formatted()) }
    }
}
