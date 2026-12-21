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
    private weak var client: RunsClient?
    private var owner: RunAccountScope?
    private var discovery: Task<RunExperienceConfiguration?, Never>?
    private var flush: Task<Void, Never>?
    private(set) var bufferedSamples: [RunExperienceSample] = []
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
        return configuration.inspectionEnabled
    }

    func reset() {
        discovery?.cancel()
        discovery = nil
        flush?.cancel()
        flush = nil
        rate = 0
        owner = nil
        bufferedSamples.removeAll()
    }

    func sample() -> RunAccountScope? {
        guard rate > 0, Double.random(in: 0..<1) < rate, owner?.current == true else { return nil }
        return owner
    }

    func record(_ stage: RunExperienceSample.Stage, since start: TimeInterval, scope: RunAccountScope,
                now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard scope == owner, scope.current, bufferedSamples.count < 24,
              (0...3600).contains(now - start),
              let sample = RunExperienceSample(stage: stage, durationMs: Int(((now - start) * 1_000).rounded()))
        else { return }

        bufferedSamples.append(sample)
        guard flush == nil else { return }
        flush = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, scope == owner else { return }
                let samples = bufferedSamples
                bufferedSamples.removeAll(keepingCapacity: true)
                if scope.current, !Task.isCancelled { try? await client?.reportExperience(samples) }
                guard !Task.isCancelled, scope == owner else { return }
                if bufferedSamples.isEmpty {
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
    private var sent: TimeInterval?
    private var result: String?
    private var observed = Set<RunExperienceSample.Stage>()
    private var lastShown: String?
    private var challenge: (id: String, at: TimeInterval)?
    private var decision: (id: String, at: TimeInterval)?
    private var recovery: TimeInterval?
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

    private func clear() {
        scope = nil
        runId = nil
        sent = nil
        result = nil
        lastShown = nil
        challenge = nil
        decision = nil
        recovery = nil
        observed.removeAll()
    }

    func beginSend() {
        clear()
        guard visible, let owner = reporter?.sample() else { return }
        scope = owner
        sent = now()
    }

    func attachRun(_ id: String) {
        if sent != nil { runId = id }
    }

    func observing(_ id: String?) -> Bool {
        visible && scope != nil && runId != nil && id == runId
    }

    func completed(run: String, messageID: String?) {
        resumed(run)
        guard observing(run), sent != nil else { return }
        result = messageID
    }

    func isResult(run: String?, messageID: String) -> Bool {
        observing(run) && result == messageID
    }

    func rendered(_ stage: RunExperienceSample.Stage, run: String) {
        guard observing(run), let scope, let sent, observed.insert(stage).inserted else { return }
        reporter?.record(stage, since: sent, scope: scope, now: now())
    }

    func receivedApproval(_ id: String, run: String) {
        guard observing(run), lastShown != id, challenge?.id != id else { return }
        resumed(run, nextApproval: id)
        challenge = (id, now())
    }

    func showedApproval(_ id: String, run: String) {
        guard observing(run), let scope, let challenge, challenge.id == id else { return }
        reporter?.record(.approvalVisible, since: challenge.at, scope: scope, now: now())
        lastShown = id
        self.challenge = nil
    }

    func deciding(_ id: String, run: String) {
        guard observing(run) else { return }
        decision = (id, now())
    }

    func recovering(_ run: String) {
        guard visible else { return }
        if !observing(run) {
            clear()
            scope = reporter?.sample()
            runId = run
        }
        recovery = now()
    }

    func recovered(_ run: String, status: RunStatus, statusDetail: String? = nil, pending: String?) {
        guard observing(run), let scope else { return }
        if let recovery {
            reporter?.record(.caughtUp, since: recovery, scope: scope, now: now())
        }
        recovery = nil

        switch status {
        case .completed:
            resumed(run)
        case .failed, .cancelled:
            decision = nil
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
        guard let decision, observing(run), let scope, nextApproval != decision.id else { return }
        reporter?.record(.approvalResume, since: decision.at, scope: scope, now: now())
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
