import Foundation

public protocol RealtimeMediaServing {
    func capabilities() async throws -> RealtimeMediaCapabilities
    func listSessions() async throws -> [RealtimeMediaSession]
    func getSession(_ id: String) async throws -> RealtimeMediaSession
    func start(_ input: StartRealtimeMediaSession) async throws -> RealtimeMediaSession
    func stop(_ id: String) async throws -> RealtimeMediaSession
    func viewerGrant(_ id: String) async throws -> RealtimeMediaViewerGrant
    func snapshot(_ id: String) async throws -> RealtimeMediaSnapshot
    func record(_ id: String, durationSeconds: Int?) async throws -> RealtimeMediaRecording
    func finishRecording(_ id: String) async throws -> RealtimeMediaRecording
    func getRecording(_ id: String) async throws -> RealtimeMediaRecording
    func listRecordings(_ id: String) async throws -> [RealtimeMediaRecording]
    func analyze(_ id: String, input: AnalyzeRealtimeMedia) async throws -> RealtimeMediaAnalysis
    func getAnalysis(_ id: String) async throws -> RealtimeMediaAnalysis
    func listAnalyses(_ id: String) async throws -> [RealtimeMediaAnalysis]
}

public final class RealtimeMediaService: RealtimeMediaServing, Sendable {
    private let api: GaiaClient
    public init(apiClient: GaiaClient) { api = apiClient }
    private func session(_ id: String) -> String { "/realtime-media/sessions/\(id.mediaPathEncoded)" }

    public func capabilities() async throws -> RealtimeMediaCapabilities {
        try await api.requestJSON("/realtime-media/capabilities")
    }
    public func listSessions() async throws -> [RealtimeMediaSession] {
        let result: RealtimeMediaSessionsResponse = try await api.requestJSON(
            "/realtime-media/sessions", queryItems: [URLQueryItem(name: "limit", value: "100")])
        return result.sessions
    }
    public func getSession(_ id: String) async throws -> RealtimeMediaSession { try await api.requestJSON(session(id)) }
    public func start(_ input: StartRealtimeMediaSession) async throws -> RealtimeMediaSession {
        try await api.requestJSON("/realtime-media/sessions", method: .POST, payload: input)
    }
    public func stop(_ id: String) async throws -> RealtimeMediaSession {
        try await api.requestJSON(session(id) + "/stop", method: .POST)
    }
    public func viewerGrant(_ id: String) async throws -> RealtimeMediaViewerGrant {
        try await api.requestJSON(session(id) + "/viewer-grants", method: .POST)
    }
    public func snapshot(_ id: String) async throws -> RealtimeMediaSnapshot {
        try await api.requestJSON(session(id) + "/snapshots", method: .POST)
    }
    public func record(_ id: String, durationSeconds: Int? = nil) async throws -> RealtimeMediaRecording {
        try await api.requestJSON(
            session(id) + "/recordings", method: .POST,
            payload: StartRealtimeMediaRecording(durationSeconds: durationSeconds))
    }
    public func finishRecording(_ id: String) async throws -> RealtimeMediaRecording {
        try await api.requestJSON("/realtime-media/recordings/\(id.mediaPathEncoded)/stop", method: .POST)
    }
    public func getRecording(_ id: String) async throws -> RealtimeMediaRecording {
        try await api.requestJSON("/realtime-media/recordings/\(id.mediaPathEncoded)")
    }
    public func listRecordings(_ id: String) async throws -> [RealtimeMediaRecording] {
        let result: RealtimeMediaRecordingsResponse = try await api.requestJSON(
            session(id) + "/recordings", queryItems: [URLQueryItem(name: "limit", value: "100")])
        return result.recordings
    }
    public func analyze(_ id: String, input: AnalyzeRealtimeMedia) async throws -> RealtimeMediaAnalysis {
        try await api.requestJSON(session(id) + "/analyses", method: .POST, payload: input)
    }
    public func getAnalysis(_ id: String) async throws -> RealtimeMediaAnalysis {
        try await api.requestJSON("/realtime-media/analyses/\(id.mediaPathEncoded)")
    }
    public func listAnalyses(_ id: String) async throws -> [RealtimeMediaAnalysis] {
        let result: RealtimeMediaAnalysesResponse = try await api.requestJSON(
            session(id) + "/analyses", queryItems: [URLQueryItem(name: "limit", value: "100")])
        return result.analyses
    }
}

extension String {
    fileprivate var mediaPathEncoded: String { addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
}
