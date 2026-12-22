import GaiaSDK
import SwiftUI

struct RunAccountScope: Equatable {
    let authority = OAuthCredentialState.shared.currentAuthority
    let profile = ServerProfile.current

    var current: Bool {
        authority == OAuthCredentialState.shared.currentAuthority && profile == ServerProfile.current
    }
}

/// One service belongs to one API endpoint. Measurements are dropped on account changes,
/// when the bounded buffer fills, or on transport failure. Chat never waits for them.
@MainActor
final class RunExperienceReporter {
    private struct Counter: Hashable {
        let stage: RunExperienceSample.Stage
        let outcome: RunExperienceCoverage.Outcome
    }

    private weak var client: RunsClient?
    private var owner: RunAccountScope?
    private var discovery: Task<RunExperienceConfiguration?, Never>?
    private var flush: Task<Void, Never>?
    private(set) var bufferedSamples: [RunExperienceSample] = []
    private(set) var conversationInspectionEnabled = false
    private var coverageEnabled = false
    private var counters: [Counter: Int] = [:]
    private var rate: Double = 0

    init(client: RunsClient) { self.client = client }

    func discover() async -> Bool {
        let scope = RunAccountScope()
        if scope != owner {
            reset()
            owner = scope
        }
        if discovery == nil {
            discovery = Task(priority: .utility) { [weak client] in
                try? await client?.getExperienceConfiguration()
            }
        }
        guard let configuration = await discovery?.value, scope == owner, scope.current else { return false }
        rate = (0...1).contains(configuration.sampleRate) ? configuration.sampleRate : 0
        conversationInspectionEnabled = configuration.conversationInspectionEnabled && configuration.inspectionEnabled
        coverageEnabled = configuration.coverageEnabled && rate > 0
        return configuration.inspectionEnabled
    }

    func reset() {
        discovery?.cancel()
        discovery = nil
        flush?.cancel()
        flush = nil
        rate = 0
        conversationInspectionEnabled = false
        coverageEnabled = false
        owner = nil
        bufferedSamples.removeAll()
        counters.removeAll()
    }

    func sample() -> RunAccountScope? {
        guard rate > 0, Double.random(in: 0..<1) < rate, owner?.current == true else { return nil }
        return owner
    }

    func record(_ stage: RunExperienceSample.Stage, since start: TimeInterval, scope: RunAccountScope,
                now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard rate > 0, scope == owner, scope.current else { return }
        guard (0...3600).contains(now - start),
              let sample = RunExperienceSample(stage: stage, durationMs: Int(((now - start) * 1_000).rounded()))
        else {
            count(stage, .discarded, scope: scope)
            return
        }
        guard bufferedSamples.count < 24 else {
            count(stage, .dropped, scope: scope)
            return
        }

        bufferedSamples.append(sample)
        scheduleFlush(scope)
    }

    /// Seven stages and three outcomes bound this dictionary to 21 keys.
    func count(_ stage: RunExperienceSample.Stage, _ outcome: RunExperienceCoverage.Outcome, scope: RunAccountScope) {
        guard coverageEnabled, scope == owner, scope.current else { return }
        let key = Counter(stage: stage, outcome: outcome)
        counters[key] = min((counters[key] ?? 0) + 1, 1_000_000)
        scheduleFlush(scope)
    }

    var bufferedCoverage: [RunExperienceCoverage] {
        counters.compactMap { key, value in
            RunExperienceCoverage(stage: key.stage, outcome: key.outcome, count: value)
        }
    }

    private func scheduleFlush(_ scope: RunAccountScope) {
        guard flush == nil else { return }
        flush = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, scope == owner else { return }
                let samples = bufferedSamples
                let coverage = coverageEnabled ? bufferedCoverage : nil
                bufferedSamples.removeAll(keepingCapacity: true)
                counters.removeAll(keepingCapacity: true)
                if scope.current, !Task.isCancelled {
                    try? await client?.reportExperience(samples, coverage: coverage)
                }
                guard !Task.isCancelled, scope == owner else { return }
                if bufferedSamples.isEmpty && counters.isEmpty {
                    flush = nil
                    return
                }
            }
        }
    }
}

/// A local, foreground-only observation. IDs are used solely for matching the submitted turn.
@MainActor
final class RunExperience {
    private static let inactiveDetails: Set<String> = [
        "waiting_for_approval", "waiting_for_budget", "waiting_for_recovery", "cancelling"
    ]

    private weak var reporter: RunExperienceReporter?
    private var scope: RunAccountScope?
    private var runId: String?
    private var result: String?
    private var starts: [RunExperienceSample.Stage: TimeInterval] = [:]
    private var lastShown: String?
    private var challenge: String?
    private var decision: String?
    private var visible = false
    private let now: () -> TimeInterval

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    func attach(_ reporter: RunExperienceReporter) { self.reporter = reporter }

    func showing(_ active: Bool) {
        visible = active
        if !active { clear() }
    }

    private func start(_ stage: RunExperienceSample.Stage, at time: TimeInterval) {
        guard let scope else { return }
        discard(stage)
        starts[stage] = time
        reporter?.count(stage, .started, scope: scope)
    }

    private func discard(_ stage: RunExperienceSample.Stage) {
        guard let scope, starts.removeValue(forKey: stage) != nil else { return }
        reporter?.count(stage, .discarded, scope: scope)
    }

    private func finish(_ stage: RunExperienceSample.Stage) {
        guard let scope, let start = starts.removeValue(forKey: stage) else { return }
        reporter?.record(stage, since: start, scope: scope, now: now())
    }

    func clear() {
        if let scope {
            for stage in starts.keys { reporter?.count(stage, .discarded, scope: scope) }
        }
        starts.removeAll(keepingCapacity: true)
        scope = nil
        runId = nil
        result = nil
        lastShown = nil
        challenge = nil
        decision = nil
    }

    func beginSend() {
        clear()
        guard visible, let owner = reporter?.sample() else { return }
        scope = owner
        let time = now()
        start(.firstActivity, at: time)
        start(.firstText, at: time)
        start(.finalRender, at: time)
    }

    func attachRun(_ id: String) {
        if starts[.finalRender] != nil { runId = id }
    }

    func observing(_ id: String?) -> Bool {
        visible && scope != nil && runId != nil && id == runId
    }

    func completed(run: String, messageID: String?) {
        resumed(run)
        guard observing(run), starts[.finalRender] != nil else { return }
        guard let messageID, !messageID.isEmpty else {
            clear()
            return
        }
        result = messageID
    }

    func isResult(run: String?, messageID: String) -> Bool {
        observing(run) && result == messageID
    }

    func rendered(_ stage: RunExperienceSample.Stage, run: String) {
        guard observing(run) else { return }
        finish(stage)
    }

    func receivedApproval(_ id: String, run: String) {
        guard observing(run), lastShown != id, challenge != id else { return }
        resumed(run, nextApproval: id)
        challenge = id
        start(.approvalVisible, at: now())
    }

    func showedApproval(_ id: String, run: String) {
        guard observing(run), challenge == id else { return }
        finish(.approvalVisible)
        lastShown = id
        self.challenge = nil
    }

    func deciding(_ id: String, run: String) {
        guard observing(run) else { return }
        discard(.approvalVisible)
        challenge = nil
        decision = id
        start(.approvalResume, at: now())
    }

    func recovering(_ run: String) {
        guard visible else { return }
        if !observing(run) {
            clear()
            scope = reporter?.sample()
            runId = run
        }
        start(.caughtUp, at: now())
    }

    func recovered(_ run: String, status: RunStatus, statusDetail: String? = nil, pending: String?) {
        guard observing(run) else { return }
        finish(.caughtUp)

        switch status {
        case .completed:
            resumed(run)
        case .failed, .cancelled:
            clear()
        case .running, .queued:
            if let pending {
                resumed(run, nextApproval: pending)
            } else if status == .running && !Self.inactiveDetails.contains(statusDetail ?? "") {
                resumed(run)
            }
        }
    }

    /// A stale snapshot can repeat the same challenge while a decision is in flight.
    /// Keep timing until new work appears, stopping before any subsequent user wait.
    func resumed(_ run: String?, nextApproval: String? = nil) {
        guard let decision, observing(run), nextApproval != decision else { return }
        finish(.approvalResume)
        self.decision = nil
    }
}

struct VisibleRunObservation: ViewModifier {
    let experience: RunExperience?
    let run: String?
    let stage: RunExperienceSample.Stage
    var approval: String?

    func body(content: Content) -> some View {
        content.background {
            if let experience, let run, experience.observing(run) {
                Color.clear
                    .allowsHitTesting(false)
                    .onScrollVisibilityChange(threshold: 0.01) { visible in
                        guard visible, UIApplication.shared.applicationState == .active else { return }
                        experience.rendered(.firstActivity, run: run)
                        if let approval {
                            experience.showedApproval(approval, run: run)
                        } else {
                            experience.rendered(stage, run: run)
                        }
                    }
                    .id(approval ?? stage.rawValue)
            }
        }
    }
}
