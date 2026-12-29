import Foundation

/// Read-only, deployment-approved definition. Never send a model, command or
/// prompt back to the server when starting work from a routine.
public struct CodeRoutine: Decodable, Identifiable, Sendable {
    public struct Run: Decodable, Identifiable, Sendable {
        public let id: String
        public let state: String
        public let updatedAt: String
        public let savedChecks: String
        public var updated: Date? { CodePairing.date(updatedAt) }
    }

    public struct Schedule: Decodable, Sendable {
        public let id: String
        public let nextAt: String
        public let remaining: Int
        public let intervalMinutes: Int
        public var nextRun: Date? { CodePairing.date(nextAt) }
    }

    public let id: String
    public let name: String
    public let targetId: String
    public let model: String
    public let kind: String
    public let prompt: String
    public let revision: String
    public let schedule: Schedule?
    public let recentRuns: [Run]?
    public let requiresPassing: String?
    public let prerequisiteMet: Bool?

    public var prerequisiteReady: Bool {
        guard let prerequisite = requiresPassing else { return prerequisiteMet != false }
        return !prerequisite.isEmpty && prerequisite != id && prerequisiteMet == true
    }

    public var usesModel: Bool { kind != "checks" }
    public var canStart: Bool {
        prerequisiteReady && !id.isEmpty && !revision.isEmpty && !targetId.isEmpty
            && ["checks", "review", "maintenance"].contains(kind) && (!usesModel || (!model.isEmpty && !prompt.isEmpty))
    }

    public struct Bounds: Sendable {
        public static let minutes = 60...10080
        public static let runs = 1...30
        public let intervalMinutes: Int
        public let limit: Int

        public init?(intervalMinutes: Int, limit: Int) {
            guard Self.minutes.contains(intervalMinutes), Self.runs.contains(limit) else { return nil }
            self.intervalMinutes = intervalMinutes
            self.limit = limit
        }
    }
}

public struct CodeHostedChecks: Decodable, Sendable {
    public struct Check: Decodable, Sendable {
        public let name: String
        public let status: String
    }
    public let sha: String
    public let state: String
    public let checks: [Check]
    public let truncated: Bool
}

private struct RoutineList: Decodable {
    let routines: [CodeRoutine]

    func validated() throws -> [CodeRoutine] {
        guard Set(routines.map(\.id)).count == routines.count,
            routines.allSatisfy({ !$0.id.isEmpty && !$0.revision.isEmpty })
        else { throw NetworkError.invalidResponse }
        for item in routines {
            guard let runs = item.recentRuns else { continue }
            guard runs.count <= 5, Set(runs.map(\.id)).count == runs.count,
                runs.allSatisfy({ CodeHandoff($0.id)?.id == $0.id })
            else { throw NetworkError.invalidResponse }
        }
        return routines
    }
}

private struct RoutineRequest: Encodable {
    let id: String
    let revision: String
    let requestId: UUID
    var intervalMinutes: Int? = nil
    var limit: Int? = nil
    var cancel: String? = nil
}

extension CodeSessionsClient {
    public func routines() async throws -> [CodeRoutine] {
        try verify()
        let response: RoutineList = try await api.requestJSON(CodeRoute.routines.path)
        try verify()
        return try response.validated()
    }

    /// Resolve through the signed-in account, even for a run listed by the server.
    /// The approved routine may have changed since this historical run.
    public func openRun(id: String, of routine: CodeRoutine) async throws -> CodeSession {
        guard routine.recentRuns?.contains(where: { $0.id == id }) == true,
            CodeHandoff(id)?.id == id
        else { throw NetworkError.invalidResponse }
        let snapshot = try await detail(id: id)
        guard snapshot.routine?.id == routine.id else { throw NetworkError.invalidResponse }
        return snapshot
    }

    public func start(_ routine: CodeRoutine, requestId: UUID) async throws -> CodeSession {
        try verify()
        guard routine.canStart else { throw NetworkError.invalidResponse }
        let body = RoutineRequest(id: routine.id, revision: routine.revision, requestId: requestId)
        let result: CodeSession = try await api.requestJSON(CodeRoute.routines.path, method: .POST, payload: body)
        guard result.targetId == routine.targetId, result.routine?.id == routine.id,
            result.routine?.kind == routine.kind, result.routine?.revision == routine.revision
        else {
            throw NetworkError.invalidResponse
        }
        return try checked(result)
    }

    public func schedule(_ routine: CodeRoutine, bounds: CodeRoutine.Bounds, requestId: UUID) async throws
        -> [CodeRoutine]
    {
        guard !isPaired, routine.canStart, routine.schedule == nil else { throw NetworkError.invalidResponse }
        return try await changeSchedule(
            RoutineRequest(
                id: routine.id, revision: routine.revision, requestId: requestId,
                intervalMinutes: bounds.intervalMinutes, limit: bounds.limit))
    }

    public func cancelSchedule(_ routine: CodeRoutine, requestId: UUID) async throws -> [CodeRoutine] {
        guard !isPaired, let id = routine.schedule?.id, !id.isEmpty else { throw NetworkError.invalidResponse }
        return try await changeSchedule(
            RoutineRequest(
                id: routine.id, revision: routine.revision,
                requestId: requestId, cancel: id))
    }

    private func changeSchedule(_ body: RoutineRequest) async throws -> [CodeRoutine] {
        try verify()
        let response: RoutineList = try await api.requestJSON(CodeRoute.schedules.path, method: .POST, payload: body)
        try verify()
        return try response.validated()
    }

    /// CI belongs to the last push. Local edits and a newer unpushed commit
    /// must never inherit checks that ran against another commit.
    public func hostedChecks(for session: CodeSession) async throws -> CodeHostedChecks {
        try verify()
        guard session.github == true, let pushed = session.pushed, !pushed.isEmpty else {
            throw NetworkError.invalidResponse
        }
        let result: CodeHostedChecks = try await api.requestJSON("\(CodeRoute.sessions.path)/\(codeSessionSegment(session.id))/ci")
        try verify()
        guard result.sha == pushed else { throw NetworkError.invalidResponse }
        return result
    }
}
