import Foundation

/// Paired Code speech is scoped to a task. It never uses the Assistant voice credential.
public enum CodeSpeech {
    public struct Catalog: Decodable, Sendable {
        public let account: String?
        public let tts: [Model]
        public let calls: [Model]
    }

    public struct Model: Decodable, Identifiable, Sendable {
        public struct ID: Hashable, Sendable {
            public let provider: String
            public let model: String
        }

        public struct Voice: Decodable, Identifiable, Sendable {
            public let id: String
            public let label: String
        }

        public let provider: String
        public let model: String
        public let label: String
        public let voices: [Voice]
        public let defaultVoice: String?
        public let textInput: Bool?
        public var id: ID { ID(provider: provider, model: model) }

        public func choice(voice: String? = nil) -> Choice? {
            let selected = voices.first { $0.id == voice } ?? voices.first { $0.id == defaultVoice } ?? voices.first
            guard let selected else { return nil }
            return Choice(provider: provider, model: model, voice: selected.id)
        }
    }

    public struct HistoryPage: Decodable, Sendable {
        public static let limit = 80
        public let messages: [Message]
        public let before: String?
        public let after: String?

        /// Older hosts ignore paging and return the entire archive in order.
        /// Slice only the requested view, so a long archive doesn't become the
        /// app's live transcript. A full export can use the original response.
        fileprivate func window(before earlier: String?, after later: String?) throws -> Self {
            guard before == nil, after == nil, !messages.isEmpty,
                  messages.count > Self.limit || earlier != nil || later != nil else { return self }

            let marker = try (earlier ?? later).map { id in
                guard let index = messages.firstIndex(where: { $0.id == id }) else { throw NetworkError.invalidResponse }
                return index
            }
            let bounds: Range<Int>
            if later != nil, let marker {
                let start = marker + 1
                bounds = start..<min(messages.count, start + Self.limit)
            } else {
                let end = marker ?? messages.count
                bounds = max(0, end - Self.limit)..<end
            }
            let rows = messages[bounds]
            return Self(messages: Array(rows), before: bounds.lowerBound > 0 ? rows.first?.id : nil,
                        after: bounds.upperBound < messages.count ? rows.last?.id : nil)
        }
    }

    public struct Choice: Codable, Sendable, Equatable {
        public let provider: String
        public let model: String
        public let voice: String
        public var id: Model.ID { Model.ID(provider: provider, model: model) }
    }

    /// A snapshot of the confirmed new-task options. A call never sends an unsent
    /// composer draft or upgrades one-turn consent to session-wide permission.
    public struct NewTask: Encodable, Sendable, Equatable {
        public let targetId: String
        public let model: String
        public let reasoningEffort: String?
        public let permissions: CodeSession.Permissions?
        public let projectId: String?
        public let expectedBase: String?
        public let branchName: String?
        public let baseBranch: String?
        public let accessMode: CodeTaskAccess?
        public let additionalTargetIds: [String]?
        public let delegation: CodeDelegation?
        public let agentEdits: Bool?
        public let agentWorkspace: CodeAgentWorkspace?

        public init(
            targetId: String, model: String, reasoningEffort: String? = nil,
            permissions: CodeSession.Permissions? = nil, projectId: String? = nil,
            workspace: CodeTaskWorkspace = .init()
        ) {
            self.targetId = targetId
            self.model = model
            self.reasoningEffort = reasoningEffort
            self.permissions = permissions?.active == true ? permissions : nil
            self.projectId = projectId
            self.expectedBase = workspace.expectedBase
            self.branchName = workspace.branchName
            self.baseBranch = workspace.baseBranch
            self.accessMode = workspace.accessMode
            self.additionalTargetIds = workspace.additionalTargetIds
            self.delegation = workspace.delegation
            self.agentWorkspace = workspace.delegation == nil ? nil : workspace.agentWorkspace
            self.agentEdits = self.agentWorkspace == nil ? nil : true
        }
    }

    public enum Destination: Sendable, Equatable {
        case existing(String)
        case newTask(NewTask)
    }

    public struct Recording: Decodable, Sendable {
        public let audio: Data
        public let mimeType: String
        public let parts: Int
    }

    public struct Message: Decodable, Identifiable, Sendable {
        public let id: String
        /// Opaque grouping identifier. Older saved conversations lack one.
        public let callId: String?
        public let kind: String?
        public let speaker: String
        public let text: String
        public let clip: Bool?
        public let at: String?
    }

    public struct Exchange: Decodable, Sendable {
        public let sessionId: String?
        public let ready: Bool
        public let closed: Bool
        public let events: [Event]
    }

    public enum Event: Decodable, Sendable {
        case audio(Data)
        case interrupted
        case transcript(Message)
        case error(String)
        case unknown

        private enum Keys: CodingKey { case type, pcm, message }

        public init(from decoder: Decoder) throws {
            let row = try decoder.container(keyedBy: Keys.self)
            switch try row.decode(String.self, forKey: .type) {
            case "audio":
                let pcm = try row.decode(Data.self, forKey: .pcm)
                guard !pcm.isEmpty, pcm.count.isMultiple(of: 2) else { throw NetworkError.invalidResponse }
                self = .audio(pcm)
            case "interrupted": self = .interrupted
            case "transcript": self = .transcript(try Message(from: decoder))
            case "error": self = .error(try row.decode(String.self, forKey: .message))
            default: self = .unknown
            }
        }
    }
}

extension CodeWorkspaceClient {
    private struct SpeechRequest: Encodable {
        let sessionId: String
        let provider: String
        let model: String
        let voice: String
        let turn: Int?
        let part: Int?

        init(_ session: String, _ choice: CodeSpeech.Choice, turn: Int? = nil, part: Int? = nil) {
            sessionId = session
            provider = choice.provider
            model = choice.model
            voice = choice.voice
            self.turn = turn
            self.part = part
        }
    }

    private func speechRequest<T: Decodable>(
        _ path: String, payload: (some Encodable)? = Optional<String>.none,
        query: [URLQueryItem] = [], renew: Bool = true
    ) async throws -> T {
        if renew { try await renewIfDue() }
        let verify = api.captureSession()
        try verify?()
        let result: T
        if let payload {
            result = try await api.requestJSON(path, method: .POST, payload: payload)
        } else {
            result = try await api.requestJSON(path, queryItems: query)
        }
        try verify?()
        return result
    }

    public func speechCatalog() async throws -> CodeSpeech.Catalog {
        let catalog: CodeSpeech.Catalog = try await speechRequest(CodeRoute.speech.path)
        for models in [catalog.tts, catalog.calls] {
            guard Set(models.map(\.id)).count == models.count,
                  models.allSatisfy({ item in
                      !item.provider.isEmpty && !item.model.isEmpty
                          && Set(item.voices.map(\.id)).count == item.voices.count
                          && item.voices.allSatisfy { !$0.id.isEmpty }
                  }) else { throw NetworkError.invalidResponse }
        }
        return catalog
    }

    public func readAnswer(
        sessionID: String, turn: Int, choice: CodeSpeech.Choice, part: Int
    ) async throws -> CodeSpeech.Recording {
        guard turn >= 0, part >= 0 else { throw NetworkError.invalidResponse }
        let result: CodeSpeech.Recording = try await speechRequest(
            CodeRoute.speechRead.path, payload: SpeechRequest(sessionID, choice, turn: turn, part: part))
        guard result.parts > part, !result.audio.isEmpty else { throw NetworkError.invalidResponse }
        return result
    }

    public func startCall(destination: CodeSpeech.Destination, choice: CodeSpeech.Choice) async throws -> String {
        struct Start: Encodable {
            let provider: String
            let model: String
            let voice: String
            let delegate = true
            var sessionId: String?
            var newTask: CodeSpeech.NewTask?
        }
        struct Call: Decodable { let id: String }
        var start = Start(provider: choice.provider, model: choice.model, voice: choice.voice)
        switch destination {
        case .existing(let id):
            guard !id.isEmpty else { throw NetworkError.invalidResponse }
            start.sessionId = id
        case .newTask(let options):
            guard !options.targetId.isEmpty, !options.model.isEmpty, options.accessMode != .full else {
                throw NetworkError.invalidResponse
            }
            start.newTask = options
        }
        let result: Call = try await speechRequest(CodeRoute.voiceStart.path, payload: start)
        guard !result.id.isEmpty else { throw NetworkError.invalidResponse }
        return result.id
    }

    public func exchangeVoice(
        id: String, sequence: Int, pcm: Data? = nil, text: String? = nil
    ) async throws -> CodeSpeech.Exchange {
        try await exchangeVoice(id: id, sequence: sequence, pcm: pcm, text: text) {
            // This overload sends a frame without a separate capture guard.
        }
    }

    /// Recheck local capture consent and the caller's remaining upload window
    /// after any asynchronous credential renewal.
    public func exchangeVoice(
        id: String, sequence: Int, pcm: Data? = nil, text: String? = nil,
        deadline: ContinuousClock.Instant? = nil,
        beforeSending: @Sendable () throws -> Void
    ) async throws -> CodeSpeech.Exchange {
        struct Request: Encodable {
            let id: String
            let sequence: Int
            let pcm: Data?
            let text: String?
        }
        guard !id.isEmpty, sequence >= 0, pcm == nil || text == nil else { throw NetworkError.invalidResponse }
        if let text, text.utf16.count > 4000 || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw NetworkError.invalidResponse
        }
        if let pcm, pcm.isEmpty || pcm.count > 24_000 || !pcm.count.isMultiple(of: 2) {
            throw NetworkError.invalidResponse
        }
        try await renewIfDue()
        let verify = api.captureSession()
        try verify?()

        let frame = Request(id: id, sequence: sequence, pcm: pcm, text: text)
        var request = try api.buildRequest(
            CodeRoute.voiceExchange.path, method: .POST, queryItems: [], body: api.encode(frame),
            headers: [:], requiresAuth: true)
        // A hung exchange must not consume the server's entire 30-second idle
        // interval. Scope this timeout to individual Code voice packets.
        try Task.checkCancellation()
        try beforeSending()
        request.timeoutInterval = 7.5
        if let deadline {
            let remaining = ContinuousClock.now.duration(to: deadline).components
            let seconds = Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18
            guard seconds > 0 else { throw URLError(.timedOut) }
            request.timeoutInterval = min(request.timeoutInterval, seconds)
        }

        let (data, response) = try await api.loadData(request, verify: verify)
        _ = try api.validate(response: response, data: data)
        let reply = try api.decode(CodeSpeech.Exchange.self, from: data)
        try verify?()
        return reply
    }

    public func stopCall(id: String) async throws {
        struct Receipt: Decodable { let closed: Bool }
        do {
            let result: Receipt = try await speechRequest(CodeRoute.voiceStop.path, payload: ["id": id], renew: false)
            guard result.closed else { throw NetworkError.invalidResponse }
        } catch NetworkError.apiError(410, _, _), NetworkError.httpError(410, _) {
            // This call already ended. Do not retry or touch a newer call.
        }
    }

    public func callHistoryPage(
        sessionID: String, before: String? = nil, after: String? = nil
    ) async throws -> CodeSpeech.HistoryPage {
        let result = try await requestHistory(sessionID: sessionID, before: before, after: after)
        return try result.window(before: before, after: after)
    }

    private func requestHistory(
        sessionID: String, before: String?, after: String?
    ) async throws -> CodeSpeech.HistoryPage {
        guard before == nil || after == nil else { throw NetworkError.invalidResponse }
        let limit = CodeSpeech.HistoryPage.limit
        var query: [URLQueryItem] = [.init(name: "sessionId", value: sessionID), .init(name: "limit", value: String(limit))]
        if let before { query.append(.init(name: "before", value: before)) }
        if let after { query.append(.init(name: "after", value: after)) }
        let result: CodeSpeech.HistoryPage = try await speechRequest(CodeRoute.voiceHistory.path, query: query)
        // The app indexes the initial page as well as subsequent pages. A
        // repeated cursor would duplicate a row when stitching the pages.
        let paged = result.before != nil || result.after != nil
        guard !paged || result.messages.count <= limit,
              result.messages.allSatisfy({ !$0.id.isEmpty && (!paged || ($0.id != before && $0.id != after)) }),
              Set(result.messages.map(\.id)).count == result.messages.count,
              result.before == nil || (result.before != before && result.before == result.messages.first?.id),
              result.after == nil || (result.after != after && result.after == result.messages.last?.id) else {
            throw NetworkError.invalidResponse
        }
        return result
    }

    /// Compatibility API for callers that explicitly request a complete export.
    public func callHistory(sessionID: String) async throws -> [CodeSpeech.Message] {
        var cursor: String?
        var pages: [[CodeSpeech.Message]] = []
        var seen = Set<String>()
        repeat {
            try Task.checkCancellation()
            let page = try await requestHistory(sessionID: sessionID, before: cursor, after: nil)
            pages.append(page.messages)
            cursor = page.before
            if let cursor, !seen.insert(cursor).inserted { throw NetworkError.invalidResponse }
        } while cursor != nil
        return pages.reversed().flatMap { $0 }
    }

    public func replayVoice(sessionID: String, messageID: String) async throws -> CodeSpeech.Recording {
        let result: CodeSpeech.Recording = try await speechRequest(
            CodeRoute.voiceReplay.path, payload: ["sessionId": sessionID, "id": messageID])
        guard result.parts == 1, !result.audio.isEmpty, result.mimeType == "audio/wav" else {
            throw NetworkError.invalidResponse
        }
        return result
    }
}
