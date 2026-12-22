import Foundation

open class RunsClient: @unchecked Sendable {
    private let apiClient: GaiaClient
    public init(apiClient: GaiaClient) { self.apiClient = apiClient }

    /// Return false from receive to stop after a terminal event, approval or pause.
    public func readEvents(
        runId: String, after: Int? = nil,
        receive: (RunEvent) async throws -> Bool
    ) async throws {
        let verify = apiClient.captureSession()
        let query = after.map { [URLQueryItem(name: "after", value: String($0))] } ?? []
        let (bytes, _) = try await apiClient.openStream(
            "/runs/\(runId)/events", queryItems: query, headers: ["Accept": "text/event-stream"])
        defer { bytes.task.cancel() }
        try await Self.readFrames(bytes) { event in
            try verify?()
            return try await receive(event)
        }
    }

    static func readFrames<Bytes: AsyncSequence>(
        _ bytes: Bytes,
        receive: (RunEvent) async throws -> Bool
    ) async throws
    where Bytes.Element == UInt8 {
        var frame = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            frame.append(byte)
            guard byte == 10 else { continue }
            let delimiter: Int
            if frame.suffix(2).elementsEqual([10, 10]) {
                delimiter = 2
            } else if frame.suffix(4).elementsEqual([13, 10, 13, 10]) {
                delimiter = 4
            } else {
                continue
            }
            let event = RunEvent(frame: String(decoding: frame.dropLast(delimiter), as: UTF8.self))
            guard try await receive(event) else { return }
            frame.removeAll(keepingCapacity: true)
        }
        try Task.checkCancellation()
        if let trailing = String(data: frame, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trailing.isEmpty
        {
            _ = try await receive(RunEvent(frame: trailing))
        }
    }

    public func getRunResult(_ runId: String) async throws -> RunResultResponse {
        let (data, _) = try await apiClient.request("/runs/\(runId)/result")
        do {
            return try apiClient.decode(RunResultResponse.self, from: data)
        } catch {
            if let fallback = fallbackRunResult(runId: runId, data: data) { return fallback }
            throw error
        }
    }

    private func fallbackRunResult(runId: String, data: Data) -> RunResultResponse? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let status = (json["status"] as? String) ?? RunStatus.completed.rawValue
        let errorMessage = (json["errorMessage"] as? String) ?? (json["error"] as? String)
        let errorCode = json["errorCode"] as? String ?? json["code"] as? String
        let errorRetryable = json["errorRetryable"] as? Bool ?? json["retryable"] as? Bool

        if let messageObject = json["message"] as? [String: Any],
            let messageData = try? JSONSerialization.data(withJSONObject: messageObject),
            let message = try? JSONDecoder().decode(Message.self, from: messageData)
        {
            return RunResultResponse(
                runId: (json["runId"] as? String) ?? runId,
                status: status,
                message: message,
                errorMessage: errorMessage,
                errorCode: errorCode,
                errorRetryable: errorRetryable
            )
        }

        return RunResultResponse(
            runId: (json["runId"] as? String) ?? runId,
            status: status,
            message: nil,
            errorMessage: errorMessage,
            errorCode: errorCode,
            errorRetryable: errorRetryable
        )
    }

    public func answerVoiceClarification(_ context: VoiceClarificationContext, text: String, commandId: String) async throws {
        guard context.isValid, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !commandId.isEmpty,
              let session = context.sessionId.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let task = context.taskId.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
            throw VoiceProtocolError.incompatible
        }
        let response: [String: String] = try await apiClient.requestJSON(
            "/voice/sessions/\(session)/tasks/\(task)/clarifications", method: .POST,
            payload: ["holdId": context.holdId, "text": text, "commandId": commandId])
        guard response["status"] == "accepted" else { throw VoiceProtocolError.uncertainCommand }
    }

    public func createRun(_ request: CreateRunRequest) async throws -> CreateRunResponse {
        try await apiClient.requestJSON("/runs", method: .POST, payload: request)
    }

    public func getConversationInspection(_ conversationId: String, before: String? = nil) async throws -> ConversationInspection {
        let operation = try GaiaOperation.getConversationInspection(conversationId: conversationId)
        let query = before.map { [URLQueryItem(name: "before", value: $0)] } ?? []
        let page: ConversationInspection = try await apiClient.requestJSON(operation.path, queryItems: query)
        guard page.conversationId == conversationId else { throw NetworkError.invalidResponse }
        return page
    }

    public func getRunInspection(_ runId: String) async throws -> RunInspection {
        let snapshot: RunInspection = try await apiClient.requestJSON(GaiaOperation.getRunInspection(runId: runId).path)
        guard snapshot.runId == runId else { throw NetworkError.invalidResponse }
        return snapshot
    }

    public func getEvaluationSample(_ runId: String) async throws -> RunEvaluationSample {
        try await apiClient.requestJSON(GaiaOperation.getRunEvaluationSample(runId: runId).path)
    }

    public func submitRunFeedback(_ runId: String, feedback: RunFeedback) async throws {
        let result: [String: Bool] = try await apiClient.requestJSON(
            GaiaOperation.rateRun(runId: runId).path, method: .POST, payload: feedback)
        guard result["ok"] == true else { throw NetworkError.invalidResponse }
    }

    public func getExperienceConfiguration() async throws -> RunExperienceConfiguration {
        try await apiClient.requestJSON(GaiaOperation.getRunExperienceConfig.path)
    }

    public func reportExperience(_ samples: [RunExperienceSample]) async throws {
        try await reportExperience(samples, coverage: nil)
    }

    /// Nil omits coverage on older servers. Send an empty array for samples from an earlier coverage batch.
    public func reportExperience(_ samples: [RunExperienceSample], coverage: [RunExperienceCoverage]?) async throws {
        struct Batch: Encodable {
            let platform = "ios"
            let samples: [RunExperienceSample]
            let coverage: [RunExperienceCoverage]?
        }

        let counts = coverage ?? []
        guard samples.count <= 24, counts.count <= 21, !samples.isEmpty || !counts.isEmpty,
              Set(counts.map { [$0.stage.rawValue, $0.outcome.rawValue] }).count == counts.count
        else { throw NetworkError.invalidResponse }

        let batch = Batch(samples: samples, coverage: coverage)
        try await apiClient.requestVoid(GaiaOperation.recordRunExperience.path, method: .POST, payload: batch)
    }

    private func encodedRunId(_ value: String) throws -> String {
        guard !value.isEmpty, let encoded = value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
            throw NetworkError.invalidURL
        }
        return encoded
    }
    public func getRunExecutionStatus(_ runId: String) async throws -> RunExecutionStatus {
        try await apiClient.requestJSON("/runs/\(encodedRunId(runId))/execution")
    }
    public func extendExecutionPolicy(_ runId: String, extension policy: RunPolicyExtension) async throws
        -> RunPolicyRevision
    {
        try await apiClient.requestJSON("/runs/\(encodedRunId(runId))/execution/extend", method: .POST, payload: policy)
    }
    public func extendSharedBudget(_ runId: String, extension policy: RunPolicyExtension) async throws -> JSONValue {
        try await apiClient.requestJSON("/runs/\(encodedRunId(runId))/budget/extend", method: .POST, payload: policy)
    }
    public func resumeInterruptedRun(_ runId: String) async throws -> ResumeRunResponse {
        try await apiClient.requestJSON(
            "/runs/\(encodedRunId(runId))/resume", method: .POST, payload: [String: String]())
    }

    public func getRun(_ runId: String) async throws -> RunDTO {
        try await apiClient.requestJSON("/runs/\(runId)")
    }

    public func listRuns(conversationId: String, hasSubagents: Bool = false) async throws -> [RunDTO] {
        var query = [
            URLQueryItem(name: "conversationId", value: conversationId), URLQueryItem(name: "limit", value: "200"),
        ]
        if hasSubagents { query.append(URLQueryItem(name: "hasSubagents", value: "true")) }
        let response: ListRunsResponse = try await apiClient.requestJSON("/runs", queryItems: query)
        return response.runs
    }

    public func listConversationRuns(conversationId: String) async throws -> [RunDTO] {
        // Retain the backend's latest-200 history limit; message history remains independent.
        let response: ListRunsResponse = try await apiClient.requestJSON(
            "/runs",
            queryItems: [
                URLQueryItem(name: "conversationId", value: conversationId),
                URLQueryItem(name: "limit", value: "200"),
            ])
        return response.runs.filter { $0.conversationId == conversationId }
    }

    public func findLatestActiveRun(conversationId: String) async throws -> RunDTO? {
        let response: ListRunsResponse = try await apiClient.requestJSON(
            "/runs",
            queryItems: [
                URLQueryItem(name: "conversationId", value: conversationId),
                URLQueryItem(name: "limit", value: "10"),
                URLQueryItem(name: "activeOnly", value: "true"),
            ])
        // Retain local guards for servers that ignore the optional active-only filter.
        return response.runs.first {
            $0.conversationId == conversationId && ($0.status == .queued || $0.status == .running)
        }
    }

    public func getRunRecovery(_ runId: String) async throws -> RunRecoveryResponse {
        try await apiClient.requestJSON("/runs/\(runId)/recovery")
    }

    public func cancelRun(_ runId: String) async throws {
        let _: [String: JSONValue] = try await apiClient.requestJSON(
            "/runs/\(runId)/cancel", method: .POST, payload: EmptyRequest())
    }

    public func approveRunApproval(_ runId: String, approvalRequestId: String) async throws {
        let _: [String: JSONValue] = try await apiClient.requestJSON(
            "/runs/\(runId)/approvals/\(approvalRequestId)/approve", method: .POST, payload: EmptyRequest())
    }

    public func rejectRunApproval(_ runId: String, approvalRequestId: String) async throws {
        let _: [String: JSONValue] = try await apiClient.requestJSON(
            "/runs/\(runId)/approvals/\(approvalRequestId)/reject", method: .POST, payload: EmptyRequest())
    }
}

private struct EmptyRequest: Encodable {}
