import GaiaSDK
import SwiftUI

func teamAttemptCount(_ count: Int) -> String {
    count == 1 ? "1 attempt" : "\(count.formatted()) attempts"
}

struct TeamInspector: View {
    let report: TeamInspectionReport
    private var team: TeamInspection { report.team }

    var body: some View {
        Section {
            overview
            if !report.timeline.isEmpty {
                TeamTimeline(report: report)
            }
            DisclosureGroup("Usage by worker") {
                TeamUsageRow(title: "Lead", usage: TeamUsage([report.lead]))
                ForEach(report.workers) { worker in
                    TeamUsageRow(title: "\(worker.title) · \(teamAttemptCount(worker.attempts.count))",
                                 usage: report.usage(worker.attempts))
                }
                if !report.revisions.isEmpty {
                    TeamUsageRow(title: "Included revisions · \(report.revisions.count)",
                                 usage: report.usage(report.revisions))
                    Text("Worker totals already include requested revisions.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if report.workers.contains(where: { $0.currentRole != nil }) {
                    Text("Attempts without a worker number are grouped by task.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if !team.allowances.isEmpty {
                allowances
            }
            if team.messages.isEmpty {
                Label("No peer messages recorded", systemImage: "bubble.left.and.bubble.right")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                TeamPeerHistory(report: report)
            }
        } header: {
            Text("Agent team")
        } footer: {
            Text("A dash means the measurement is unavailable.")
        }
        if !team.assignments.isEmpty {
            Section("Team tasks") {
                ForEach(team.assignments, id: \.key) { task in
                    TeamTaskRow(report: report, task: task)
                }
            }
        }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(inspectionLabel(team.status), systemImage: "person.3.fill").font(.headline)
            Text("\(team.accepted) of \(team.tasks) accepted · \(teamAttemptCount(team.attempts))")
            if team.tasks > 0 {
                ProgressView(value: Double(team.accepted), total: Double(team.tasks)).accessibilityHidden(true)
            }
            let elapsed = team.startedAt.flatMap { InspectionTime.between($0, team.finishedAt) }
            LabeledContent("Elapsed", value: elapsed.map(InspectionTime.format) ?? "—")
            LabeledContent("Peak concurrent attempts", value: countLabel(team.peakConcurrentAttempts))
            if report.partial {
                Label("Partial history. Some usage may be missing.", systemImage: "exclamationmark.triangle")
            }
            Divider()
            TeamUsageRow(title: "Lead and all descendants", usage: TeamUsage([report.total]))
        }
        .font(.subheadline).monospacedDigit()
        .padding(.vertical, 4)
        .accessibilityIdentifier("inspection.team.summary")
    }

    private var allowances: some View {
        DisclosureGroup("Budget and allowances") {
            ForEach(team.allowances, id: \.resource) { item in
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.resource == "costMicroUnits" ? "Cost in micro-units" : inspectionLabel(item.resource))
                        .font(.subheadline.weight(.medium))
                    Text("\(item.used) of \(item.limit) used · \(item.remaining) remaining")
                        .font(.footnote).monospacedDigit()
                    if item.limit > 0 {
                        ProgressView(value: Double(min(item.used, item.limit)), total: Double(item.limit))
                            .accessibilityHidden(true)
                    }
                }.accessibilityElement(children: .combine)
            }
            Text("Allowances track reservations. Final provider charges can differ.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct TeamUsageRow: View {
    let title: String
    let usage: TeamUsage

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.medium))
            Text("\(countLabel(usage.input)) input · \(countLabel(usage.output)) output tokens")
            if let reported = usage.reported { Text("Reported · \(reported.formatted()) micro-units") }
            if let estimated = usage.estimated { Text("Estimated · \(estimated.formatted()) micro-units") }
            if usage.reported == nil && usage.estimated == nil {
                Text("Cost unavailable")
            }
            if let missing = usage.missingTokens, missing > 0 {
                Text("Incomplete token reports · \(missing)")
            }
            if let unpriced = usage.unpriced, unpriced > 0 {
                Text("Unpriced reservations · \(unpriced)")
            }
            if usage.incomplete {
                Label("Partial usage", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.footnote).monospacedDigit()
        .accessibilityElement(children: .combine)
    }
}

private struct TeamTaskRow: View {
    let report: TeamInspectionReport
    let task: TeamInspection.Assignment

    var body: some View {
        DisclosureGroup {
            if !task.dependsOn.isEmpty {
                ForEach(task.dependsOn, id: \.self) { key in
                    let state = report.team.assignments.first { $0.key == key }?.state
                    Label("Requires \(key) · \(state.map(inspectionLabel) ?? "Unavailable")",
                          systemImage: state == "accepted" ? "checkmark.circle" : "clock")
                }
                LabeledContent("Prerequisite wait", value: waitLabel(task.dependencyWaitMs))
            }
            let history = task.reviewHistory
            if !history.isEmpty {
                TeamReviewHistory(history: history)
            }
            if task.attempts.isEmpty {
                Text("No attempts recorded").foregroundStyle(.secondary)
            } else {
                if task.attempts.count > 1 {
                    TeamUsageRow(title: "Task usage", usage: report.usage(task.attempts))
                }
                ForEach(task.attempts, id: \.attempt) { attempt in
                    attemptDetails(attempt)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(task.key).font(.headline)
                Text("Current role · \(task.role) · \(inspectionLabel(task.state))")
                Text("\(prerequisites) · \(teamAttemptCount(task.attempts.count))")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical, 3)
        }
        .font(.subheadline)
    }

    private var prerequisites: String {
        switch task.dependsOn.count {
        case 0: "No prerequisites"
        case 1: "1 prerequisite"
        default: "\(task.dependsOn.count) prerequisites"
        }
    }

    @ViewBuilder private func attemptDetails(_ attempt: TeamInspection.Attempt) -> some View {
        let node = report.child(attempt)
        VStack(alignment: .leading, spacing: 6) {
            Text("Attempt \(attempt.attempt) · \(inspectionLabel(attempt.status))").font(.headline)
            if let worker = attempt.workerLabel {
                Label(worker, systemImage: "person").font(.subheadline)
            }
            if attempt.revisionRequested {
                Label("Requested revision", systemImage: "arrow.uturn.backward")
            }
            if let admitted = attempt.admittedAt {
                Text("Admitted \(inspectionTimestamp(admitted))")
            }
            let duration = attempt.admittedAt.flatMap { InspectionTime.between($0, attempt.completedAt) }
            LabeledContent("Duration", value: duration.map(InspectionTime.format) ?? "—")
            if let finished = attempt.completedAt { Text("Finished \(inspectionTimestamp(finished))") }
            if attempt.pendingApproval == true {
                Label("Waiting for approval", systemImage: "clock")
            }
            LabeledContent("Completed approval waits", value: waitLabel(attempt.approvalWaitMs))
            if let decision = attempt.decision, task.showsAttemptDecision(attempt) {
                Text("Decision · \(TeamReviewHistory.decisionLabel(decision))").fontWeight(.medium)
                if let at = attempt.decidedAt { Text(inspectionTimestamp(at)) }
            }
            LabeledContent("Wait for first review", value: waitLabel(attempt.reviewWaitMs))
            if let node {
                TeamUsageRow(title: node.model ?? "Model unavailable", usage: TeamUsage([node.usage]))
            } else {
                Text("Worker run and usage unavailable").foregroundStyle(.secondary)
            }
        }.font(.footnote).monospacedDigit().padding(.vertical, 4)
        if let node {
            NavigationLink(value: node.runId) {
                Label("Inspect attempt \(attempt.attempt)", systemImage: "chart.bar.xaxis")
            }
        }
    }

    private func waitLabel(_ milliseconds: Int?) -> String {
        guard let milliseconds, milliseconds >= 0 else { return "—" }
        return InspectionTime.format(Double(milliseconds))
    }
}

private struct TeamReviewHistory: View {
    let history: [TeamInspection.Review]

    var body: some View {
        Text("Review history").font(.subheadline.weight(.semibold))
        ForEach(history.indices, id: \.self) { index in
            let review = history[index]
            VStack(alignment: .leading, spacing: 4) {
                let scope = review.attempt.map { "Attempt \($0)" } ?? "Task"
                Text("\(scope) · \(Self.decisionLabel(review.decision))").fontWeight(.medium)
                Text("\(inspectionLabel(review.actor)) · \(inspectionTimestamp(review.decidedAt))")
                    .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            }
            .accessibilityElement(children: .combine)
        }
    }

    static func decisionLabel(_ value: String) -> String {
        switch value {
        case "accept": "Accepted"
        case "revise": "Changes requested"
        case "block": "Blocked"
        case "abandon": "Abandoned"
        default: inspectionLabel(value)
        }
    }
}

private struct TeamTimeline: View {
    let report: TeamInspectionReport

    var body: some View {
        DisclosureGroup("Worker timeline") {
            Text("Each bar runs from admission to completion, including waits. Tap an attempt to inspect its run.")
                .font(.footnote).foregroundStyle(.secondary)
            ForEach(report.timeline.indices, id: \.self) { index in
                let interval = report.timeline[index]
                if let child = report.child(interval.attempt) {
                    NavigationLink(value: child.runId) { row(interval) }
                        .accessibilityHint("Inspect this attempt")
                        .accessibilityIdentifier("inspection.team.timeline.\(index)")
                } else {
                    row(interval)
                }
            }
        }
    }

    private func row(_ interval: TeamInspectionReport.Interval) -> some View {
        let attempt = interval.attempt
        let offset = report.offset(interval)
        return VStack(alignment: .leading, spacing: 5) {
            Text("\(interval.task) · Attempt \(attempt.attempt)").font(.subheadline.weight(.medium))
            if let worker = attempt.workerLabel { Text(worker).font(.caption) }
            Text([inspectionLabel(attempt.status), offset.map { "Start +" + InspectionTime.format($0) },
                  interval.duration.map { "Duration " + InspectionTime.format($0) }]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            if let offset, let duration = interval.duration, report.span > 0 {
                GeometryReader { geo in
                    let width = geo.size.width
                    Capsule().fill(.quaternary)
                    Capsule().fill(attempt.status == "failed" ? Color.red : Color.accentColor)
                        .frame(width: max(2, width * duration / report.span))
                        .offset(x: min(max(0, width - 2), width * offset / report.span))
                }.frame(height: 6).accessibilityHidden(true)
            }
        }.padding(.vertical, 3).accessibilityElement(children: .combine)
    }
}

private struct TeamPeerHistory: View {
    let report: TeamInspectionReport
    private var messages: [TeamInspection.Message] { report.team.messages }

    var body: some View {
        DisclosureGroup {
            Text("Retrieval means a worker fetched the message from its inbox. It may not have acted on it.")
                .font(.footnote).foregroundStyle(.secondary)
            ForEach(messages.indices, id: \.self) { index in
                let item = messages[index]
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(report.participant(item.senderRunId)) → \(report.participant(item.recipientRunId))")
                        .font(.subheadline.weight(.medium))
                    Text("Queued \(inspectionTimestamp(item.queuedAt))")
                    if item.status == "retrieved", let at = item.retrievedAt {
                        Text("Retrieved \(inspectionTimestamp(at))")
                        if let delay = InspectionTime.between(item.queuedAt, at) {
                            Text("Inbox delay · \(InspectionTime.format(delay))")
                        }
                    } else {
                        Text(item.status == "unretrieved" ? "Not retrieved" : inspectionLabel(item.status))
                    }
                }.font(.footnote).monospacedDigit().accessibilityElement(children: .combine)
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Peer messages")
                Text("\(messages.filter { $0.status == "retrieved" }.count) of \(messages.count) retrieved")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

private func inspectionTimestamp(_ raw: String) -> String {
    let format = Date.FormatStyle(date: .abbreviated, time: .standard).secondFraction(.fractional(3))
    return RunStatusPresentation.timestamp(raw)?.formatted(format) ?? "—"
}
