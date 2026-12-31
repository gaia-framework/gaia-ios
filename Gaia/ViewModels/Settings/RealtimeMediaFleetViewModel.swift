import GaiaSDK
import Foundation
import Combine

@MainActor
final class RealtimeMediaFleetViewModel: ObservableObject {
    @Published private(set) var capabilities: RealtimeMediaCapabilities?
    @Published private(set) var sessions: [RealtimeMediaSession] = []
    @Published private(set) var recordings: [String: [RealtimeMediaRecording]] = [:]
    @Published private(set) var analyses: [String: [RealtimeMediaAnalysis]] = [:]
    @Published private(set) var snapshots: [String: RealtimeMediaSnapshot] = [:]
    @Published private(set) var busy: Set<String> = []
    @Published private(set) var error: String?
    @Published private(set) var restored = false
    @Published var prompt = "Describe important activity in this camera view."
    @Published var frameCount = 3
    @Published var retainEvidence = false
    @Published var selectedProfiles: [String: String] = [:]

    let service: any RealtimeMediaServing
    private var generation = UUID()
    private var refreshing = false
    private var operationRevision = 0
    private var mutationTasks: [String: Task<Void, Never>] = [:]
    private var startKeys: [String: StartRealtimeMediaSession] = [:]
    private var inspectedSessions: Set<String> = []
    @Published private(set) var loadingHistory: Set<String> = []
    @Published private(set) var historyErrors: Set<String> = []
    private var errorIsRefresh = false

    init(service: any RealtimeMediaServing) { self.service = service }
    static func sourceKey(deviceId: String, sourceId: String) -> String { deviceId + ":" + sourceId }

    var pollingSeconds: UInt64 {
        sessions.contains(where: \.active) || recordings.values.joined().contains(where: \.active) || analyses.values.joined().contains(where: \.active) ? 5 : 30
    }

    func currentSession(deviceId: String, sourceId: String) -> RealtimeMediaSession? {
        sessions.filter { $0.deviceId == deviceId && $0.sourceId == sourceId }.sorted { $0.updatedAt > $1.updatedAt }.first
    }

    func poll() async {
        while !Task.isCancelled {
            await refresh()
            do { try await Task.sleep(nanoseconds: pollingSeconds * 1_000_000_000) }
            catch { break }
        }
    }

    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        let current = generation
        let revision = operationRevision
        defer { if current == generation { refreshing = false } }
        do {
            let capability = try await service.capabilities()
            let loaded = capability.enabled ? try await service.listSessions() : []
            try Task.checkCancellation()
            guard current == generation, revision == operationRevision else { return }
            capabilities = capability
            sessions = loaded.sorted { $0.updatedAt > $1.updatedAt }
            for session in loaded where session.active {
                let key = Self.sourceKey(deviceId: session.deviceId, sourceId: session.sourceId)
                if startKeys[key]?.profileId == session.profileId { startKeys[key] = nil }
            }
            // Terminal sessions can still have finalizing recordings or a running vision Run.
            for session in loaded {
                let newest = currentSession(deviceId: session.deviceId, sourceId: session.sourceId)?.id == session.id
                let pending = recordings[session.id]?.contains(where: \.active) == true || analyses[session.id]?.contains(where: \.active) == true
                guard newest || pending || session.active else { continue }
                let captured = try await service.listRecordings(session.id)
                let analyzed = try await service.listAnalyses(session.id)
                try Task.checkCancellation()
                guard current == generation, revision == operationRevision else { return }
                recordings[session.id] = captured.sorted { $0.createdAt > $1.createdAt }
                analyses[session.id] = analyzed.sorted { $0.createdAt > $1.createdAt }
                inspectedSessions.insert(session.id)
            }
            restored = true
            if errorIsRefresh { clearError() }
        } catch is CancellationError { /* Cancellation needs no error message. */ }
        catch {
            guard current == generation, revision == operationRevision, !Task.isCancelled else { return }
            guard self.error == nil || errorIsRefresh else { return }
            self.error = "Could not refresh live media. Check your connection and refresh before starting another operation."
            errorIsRefresh = true
        }
    }

    func start(device: ConnectedDevice, source: RealtimeMediaSource, profileId: String) {
        let key = Self.sourceKey(deviceId: device.id, sourceId: source.sourceId)
        guard !busy.contains(key), restored, capabilities?.ready == true, device.status == "online", source.publisherModes.contains("whip"),
              source.profiles.contains(where: { $0.id == profileId }), currentSession(deviceId: device.id, sourceId: source.sourceId)?.active != true else { return }
        if let pending = startKeys[key], pending.profileId != profileId {
            setOperationError("The previous start is still unconfirmed. Retry its original profile or refresh to recover the active stream.")
            return
        }
        let input = startKeys[key] ?? StartRealtimeMediaSession(deviceId: device.id, sourceId: source.sourceId,
            profileId: profileId, idempotencyKey: UUID().uuidString)
        startKeys[key] = input
        mutate(key: key) { [self] current in
            let session = try await service.start(input)
            guard current == generation else { return }
            sessions.removeAll { $0.id == session.id }
            sessions.insert(session, at: 0)
            startKeys[key] = nil
        }
    }

    func stop(_ session: RealtimeMediaSession) {
        mutate(key: Self.stopKey(session.id)) { [self] current in
            let stopped = try await service.stop(session.id)
            guard current == generation else { return }
            sessions.removeAll { $0.id == stopped.id }; sessions.insert(stopped, at: 0)
        }
    }

    func snapshot(_ session: RealtimeMediaSession) {
        guard canAcquire(session) else { return }
        mutate(key: Self.sourceKey(deviceId: session.deviceId, sourceId: session.sourceId)) { [self] current in
            let snapshot = try await service.snapshot(session.id)
            guard current == generation else { return }
            snapshots[session.id] = snapshot
        }
    }

    func record(_ session: RealtimeMediaSession, durationSeconds: Int? = nil) {
        guard canAcquire(session), recordings[session.id]?.contains(where: \.active) != true else { return }
        mutate(key: Self.sourceKey(deviceId: session.deviceId, sourceId: session.sourceId)) { [self] current in
            let recording = try await service.record(session.id, durationSeconds: durationSeconds)
            guard current == generation else { return }
            recordings[session.id, default: []].insert(recording, at: 0)
        }
    }

    func finish(_ recording: RealtimeMediaRecording, session: RealtimeMediaSession) {
        mutate(key: Self.finishKey(recording.id)) { [self] current in
            let result = try await service.finishRecording(recording.id)
            guard current == generation else { return }
            recordings[session.id]?.removeAll { $0.id == result.id }
            recordings[session.id, default: []].insert(result, at: 0)
        }
    }

    func analyze(_ session: RealtimeMediaSession) {
        guard canAcquire(session), capabilities?.visionEnabled == true else { return }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 8000, (1...5).contains(frameCount) else {
            setOperationError("Analysis requires a prompt of at most 8,000 characters and 1 to 5 frames."); return
        }
        let input = AnalyzeRealtimeMedia(prompt: text, frameCount: frameCount, retainEvidence: retainEvidence)
        mutate(key: Self.sourceKey(deviceId: session.deviceId, sourceId: session.sourceId)) { [self] current in
            let result = try await service.analyze(session.id, input: input)
            guard current == generation else { return }
            analyses[session.id, default: []].insert(result, at: 0)
        }
    }

    static func finishKey(_ recordingId: String) -> String { "finish:" + recordingId }
    static func stopKey(_ sessionId: String) -> String { "stop:" + sessionId }

    func canAcquire(_ session: RealtimeMediaSession) -> Bool {
        restored && capabilities?.ready == true && session.state == "live" && !busy.contains(Self.stopKey(session.id))
    }
    func loadHistory(_ sessionId: String) async {
        guard !loadingHistory.contains(sessionId), !inspectedSessions.contains(sessionId) else { return }
        let current = generation
        loadingHistory.insert(sessionId)
        historyErrors.remove(sessionId)
        defer { if current == generation { loadingHistory.remove(sessionId) } }
        do {
            async let captured = service.listRecordings(sessionId)
            async let analyzed = service.listAnalyses(sessionId)
            let result = try await (captured, analyzed)
            try Task.checkCancellation()
            guard current == generation else { return }
            recordings[sessionId] = result.0.sorted { $0.createdAt > $1.createdAt }
            analyses[sessionId] = result.1.sorted { $0.createdAt > $1.createdAt }
            inspectedSessions.insert(sessionId)
        } catch {
            guard current == generation, !Task.isCancelled else { return }
            historyErrors.insert(sessionId)
        }
    }

    func clearError() { error = nil; errorIsRefresh = false }

    private func setOperationError(_ message: String) {
        error = message
        errorIsRefresh = false
    }

    func suspend(clear: Bool = false) {
        generation = UUID()
        mutationTasks.values.forEach { $0.cancel() }
        mutationTasks.removeAll()
        busy.removeAll()
        refreshing = false
        loadingHistory = []
        historyErrors = []
        restored = false
        if clear {
            sessions = []; recordings = [:]; analyses = [:]; snapshots = [:]; startKeys = [:]
            inspectedSessions = []
            capabilities = nil; clearError(); prompt = "Describe important activity in this camera view."
            frameCount = 3; retainEvidence = false; selectedProfiles = [:]
        }
    }

    private func mutate(key: String, operation: @escaping (UUID) async throws -> Void) {
        guard !busy.contains(key) else { return }
        busy.insert(key)
        operationRevision += 1
        clearError()
        let current = generation
        mutationTasks[key] = Task { [weak self] in
            guard let self else { return }
            defer {
                if current == generation { busy.remove(key); mutationTasks[key] = nil }
            }
            do { try await operation(current); try Task.checkCancellation() }
            catch is CancellationError { return }
            catch {
                guard current == generation else { return }
                setOperationError("The media operation could not be confirmed. Refresh and check its status before trying again.")
            }
            guard current == generation else { return }
            operationRevision += 1
            await refresh()
        }
    }
}
