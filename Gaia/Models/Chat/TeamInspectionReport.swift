import Foundation
import GaiaSDK

extension TeamInspection.Attempt {
    var workerLabel: String? {
        let title = worker.flatMap { $0 > 0 ? "Worker \($0)" : nil }
        let parts = [title, role].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension TeamInspection.Assignment {
    /// Keep decisions with no attempt and repeated decisions on the same attempt.
    /// Equal timestamps retain the server's order. Unparseable times stay visible last.
    var reviewHistory: [TeamInspection.Review] {
        (reviews ?? [])
            .map { (item: $0, date: RunStatusPresentation.timestamp($0.decidedAt) ?? .distantFuture) }
            .sorted { $0.date < $1.date }
            .map(\.item)
    }

    func showsAttemptDecision(_ attempt: TeamInspection.Attempt) -> Bool {
        guard let decision = attempt.decision else { return false }
        return reviews?.contains { $0.attempt == attempt.attempt && $0.decision == decision } != true
    }
}

/// Joins one inspection snapshot in memory. Reused workers have a distinct child run per attempt.
struct TeamInspectionReport {
    struct Interval {
        let task: String
        let attempt: TeamInspection.Attempt
        let start: Date?
        let end: Date?

        var duration: Double? {
            guard let start, let end, end >= start else { return nil }
            return end.timeIntervalSince(start) * 1_000
        }
    }

    struct Worker: Identifiable {
        enum Key: Hashable {
            case worker(Int)
            case task(String)
        }
        let id: Key
        let attempts: [TeamInspection.Attempt]
        let currentRole: String?

        var title: String {
            switch id {
            case .worker(let number):
                let roles = Set(attempts.compactMap(\.role)).sorted()
                return (["Worker \(number)"] + roles).joined(separator: " · ")
            case .task(let key):
                return "Task \(key)" + (currentRole.map { " · Current role \($0)" } ?? "")
            }
        }
    }

    let team: TeamInspection
    let lead: RunInspection.Usage
    let total: RunInspection.Usage?
    let partial: Bool
    let timeline: [Interval]
    let workers: [Worker]
    let revisions: [TeamInspection.Attempt]
    let origin: Date?
    let span: Double
    private let children: [String: RunInspection.Node]
    private let participants: [String: Interval]

    init(team: TeamInspection, run: RunInspection) {
        self.team = team
        lead = run.usage
        total = run.tree?.usage
        let intervals = team.assignments.flatMap { task in
            task.attempts.map {
                Interval(task: task.key, attempt: $0, start: RunStatusPresentation.timestamp($0.admittedAt),
                         end: RunStatusPresentation.timestamp($0.completedAt))
            }
        }
        timeline = intervals.sorted { ($0.start ?? .distantFuture) < ($1.start ?? .distantFuture) }
        let first = (intervals.compactMap(\.start) + [RunStatusPresentation.timestamp(team.startedAt)].compactMap { $0 }).min()
        let last = (intervals.compactMap(\.end) + [RunStatusPresentation.timestamp(team.finishedAt)].compactMap { $0 }).max()
        origin = first
        span = first.flatMap { start in last.map { $0.timeIntervalSince(start) * 1_000 } } ?? 0

        // An ambiguous mapping must not open a worker or charge the same run twice.
        let unique = Dictionary(grouping: intervals, by: \.attempt.childRunId).compactMapValues {
            $0.count == 1 ? $0.first : nil
        }
        participants = unique
        let owned = (run.tree?.nodes ?? []).filter {
            $0.parentRunId == run.runId && !$0.runId.isEmpty && $0.runId != run.runId && unique[$0.runId] != nil
        }
        children = Dictionary(grouping: owned, by: \.runId).compactMapValues { $0.count == 1 ? $0.first : nil }
        partial = team.partial || run.tree?.partial != false || children.count != team.attempts
            || intervals.count != team.attempts || team.assignments.count != team.tasks
            || ["active", "sealed"].contains(team.status) || !run.gaps.isEmpty
        workers = Self.groupWorkers(team.assignments)
        revisions = intervals.map(\.attempt).filter(\.revisionRequested)
    }

    private static func groupWorkers(_ tasks: [TeamInspection.Assignment]) -> [Worker] {
        var grouped: [Worker.Key: [TeamInspection.Attempt]] = [:]
        var roles: [Worker.Key: String] = [:]
        for task in tasks {
            for attempt in task.attempts {
                let key: Worker.Key
                if let number = attempt.worker, number > 0 {
                    key = .worker(number)
                } else {
                    // A role can change or be shared by unrelated tasks. It never identifies a worker.
                    key = .task(task.key)
                    roles[key] = task.role
                }
                grouped[key, default: []].append(attempt)
            }
        }
        return grouped.map { Worker(id: $0.key, attempts: $0.value, currentRole: roles[$0.key]) }.sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    func child(_ attempt: TeamInspection.Attempt) -> RunInspection.Node? {
        children[attempt.childRunId]
    }

    func participant(_ id: String) -> String {
        guard let entry = participants[id] else { return "Unknown attempt" }
        return "\(entry.task) · Attempt \(entry.attempt.attempt)"
    }

    func assignment(for id: String) -> String? {
        children[id] == nil ? nil : participant(id)
    }

    func offset(_ interval: Interval) -> Double? {
        guard let origin, let start = interval.start else { return nil }
        return start.timeIntervalSince(origin) * 1_000
    }

    func usage(_ attempts: [TeamInspection.Attempt]) -> TeamUsage {
        TeamUsage(attempts.map { child($0)?.usage })
    }
}

/// Report the known portions separately. An absent value never becomes zero.
struct TeamUsage {
    let input: Int?
    let output: Int?
    let reported: Int?
    let estimated: Int?
    let missingTokens: Int?
    let unpriced: Int?
    let incomplete: Bool

    init(_ records: [RunInspection.Usage?]) {
        let rows = records.compactMap { $0 }
        func sum(_ field: KeyPath<RunInspection.Usage, Int?>) -> Int? {
            var result: Int?
            for row in rows {
                guard let value = row[keyPath: field] else { continue }
                let next = (result ?? 0).addingReportingOverflow(value)
                guard !next.overflow else { return nil }
                result = next.partialValue
            }
            return result
        }
        input = sum(\.inputTokens)
        output = sum(\.outputTokens)
        reported = sum(\.reportedCostMicroUnits)
        estimated = sum(\.estimatedCostMicroUnits)
        missingTokens = sum(\.missingTokenReports)
        unpriced = sum(\.unpriced)
        incomplete = rows.count != records.count || rows.contains {
            $0.inputTokens == nil || $0.outputTokens == nil || $0.missingTokenReports != 0 ||
            ($0.reportedCostMicroUnits == nil && $0.estimatedCostMicroUnits == nil) || $0.unpriced != 0
        }
    }
}
