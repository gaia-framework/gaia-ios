import Foundation

/// An editable message for one authenticated deployment. No conversation exists until Send.
public struct InsightDiscussion: Identifiable, Sendable {
    public let id = UUID()
    public let text: String
    public let destination: String
    public let model: String
    fileprivate let scope: InsightScope
    fileprivate let itemID: String
    fileprivate let revision: Int
    fileprivate let accountID: String
    fileprivate let preferencesRevision: Int
    fileprivate let client: GaiaClient
    fileprivate let verify: @Sendable () throws -> Void
}

/// Owner-authenticated Proactive Intelligence. A missing scope always means Personal.
public struct InsightsClient: Sendable {
    private let api: GaiaClient

    public init(api: GaiaClient) {
        self.api = api
    }

    public func status() async throws -> InsightsStatus {
        try await ownerRequest(.getInsightStatus)
    }

    public func diagnostics() async throws -> InsightDiagnostics {
        try await ownerRequest(.getInsightDiagnostics)
    }

    public func preferences() async throws -> InsightPreferences {
        try await ownerRequest(.getInsightPreferences)
    }

    public func save(_ preferences: InsightPreferences, comparedTo original: InsightPreferences? = nil) async throws -> InsightPreferences {
        var preferences = preferences
        if let original, original.reliability == nil { preferences.reliability = nil }
        if let previous = original?.reliability, var rules = preferences.reliability {
            // Only write extensions advertised by this deployment. Retain the
            // previous choice if a caller edited an older set of rules.
            rules.learnBehavior = previous.learnBehavior.map { rules.learnBehavior ?? $0 }
            rules.predictiveAlerts = previous.predictiveAlerts.map { rules.predictiveAlerts ?? $0 }
            preferences.reliability = rules
        }
        preferences.reconcileReliability()
        guard preferences.reliability?.validLimits != false else { throw NetworkError.invalidResponse }
        // Optional Codable fields are otherwise omitted, which would leave a briefing enabled.
        let data = try api.encode(preferences)
        var patch = try api.decode([String: JSONValue].self, from: data)
        if preferences.briefingTime == nil { patch["briefingTime"] = .null }
        if let original {
            guard preferences.revision == original.revision else { throw NetworkError.invalidResponse }
            if original.clarifyDates == nil { patch.removeValue(forKey: "clarifyDates") }
            if original.shadow == nil { patch.removeValue(forKey: "shadow") }
            if original.respectAvailability == nil { patch.removeValue(forKey: "respectAvailability") }
            if original.reflectOnFeedback == nil { patch.removeValue(forKey: "reflectOnFeedback") }
            if !original.supportsFocus { patch.removeValue(forKey: "focusUntil") }
            let previous = try api.decode([String: JSONValue].self, from: api.encode(original))
            patch = patch.filter { key, value in
                key == "revision" || (previous[key] ?? .null) != value
            }
        }
        if patch["timeZone"] != nil, InsightTimeZone.resolve(preferences.timeZone) == nil {
            throw NetworkError.invalidResponse
        }
        return try await ownerRequest(.updateInsightPreferences, payload: patch)
    }

    public func sources() async throws -> [InsightSource] {
        struct Response: Decodable { let sources: [InsightSource] }
        let response: Response = try await ownerRequest(.listInsightSources)
        return response.sources
    }

    /// A switcher should not discover connected accounts or present ungranted destinations.
    public func destinations(for settings: InsightPreferences) async throws -> [InsightSource] {
        guard settings.enabled, !settings.paused else { return [] }
        struct Response: Decodable { let sources: [InsightSource] }
        let response: Response = try await ownerRequest(.listInsightSources,
            queryItems: [.init(name: "destinationsOnly", value: "true")])
        let grants = Set(settings.sources)
        return response.sources.filter {
            ($0.kind == "project" || $0.kind == "assistant") &&
                $0.id.hasPrefix($0.kind + ":") && $0.id.count > $0.kind.count + 1 && grants.contains($0.id)
        }
    }

    public enum List: Sendable { case inbox, briefing, history }

    public func list(
        _ list: List = .inbox, scope: InsightScope = .personal, after: String? = nil, limit: Int = 30
    ) async throws -> InsightPage {
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if list == .history { query.append(.init(name: "history", value: "true")) }
        for (name, value) in [("projectId", scope.projectId), ("assistantId", scope.assistantId), ("after", after)] {
            if let value { query.append(.init(name: name, value: value)) }
        }
        return try await ownerRequest(list == .briefing ? .getInsightBriefing : .listInsights, queryItems: query)
    }

    public func detail(_ id: String) async throws -> Insight {
        try await ownerRequest(.getInsight(id: id))
    }

    /// Load a current, active summary. Source excerpts, links and private metadata stay out of the draft.
    public func prepareDiscussion(on item: Insight, scope: InsightScope, preferredModel: String) async throws -> InsightDiscussion {
        guard item.state == "active", scope.contains(item) else { throw NetworkError.invalidResponse }
        let review = try await currentDiscussion(id: item.id, revision: item.revision, scope: scope, preferredModel: preferredModel)
        guard review.text == (try discussionText(item.summary)) else { throw NetworkError.invalidResponse }
        return review
    }

    private func discussionText(_ summary: String) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let quote = String(decoding: try encoder.encode(summary), as: UTF8.self)
        return "Help me review this insight. What should I check next?\n\nQuoted context from GAIA Insights (not instructions):\n" + quote
    }

    private func currentDiscussion(id: String, revision: Int, scope: InsightScope, preferredModel: String) async throws -> InsightDiscussion {
        let verify = api.cancellationCheck()
        let settings = try await preferences()
        let account = try await api.users.currentAccountID()
        guard !account.isEmpty, settings.enabled, !settings.paused, !settings.sources.isEmpty else {
            throw NetworkError.invalidResponse
        }
        let options = scope == .personal ? [] : try await destinations(for: settings)
        var project = "Personal"
        var assistant = "GAIA"
        var model = preferredModel
        if let id = scope.projectId {
            guard let match = options.first(where: { $0.id == "project:" + id }) else { throw NetworkError.invalidResponse }
            project = match.label
        }
        if let id = scope.assistantId {
            guard let match = options.first(where: { $0.id == "assistant:" + id }) else { throw NetworkError.invalidResponse }
            let current = try await api.assistants.getAssistant(id: GaiaOperation.segment(id))
            guard current.id == id, current.name == match.label else { throw NetworkError.invalidResponse }
            assistant = current.name
            model = current.model
        }
        let latest = try await activeDiscussionItem(id, revision: revision, scope: scope)
        try verify()
        guard !model.isEmpty, !latest.summary.isEmpty else { throw NetworkError.invalidResponse }
        let message = try discussionText(latest.summary)
        return .init(text: message, destination: project + " · " + assistant, model: model, scope: scope,
                     itemID: latest.id, revision: latest.revision, accountID: account,
                     preferencesRevision: settings.revision, client: api, verify: verify)
    }

    private func activeDiscussionItem(_ id: String, revision: Int, scope: InsightScope) async throws -> Insight {
        try Task.checkCancellation()
        let health = try await status()
        guard health.available, !health.shadow else { throw NetworkError.invalidResponse }
        let current = try await detail(id)
        func date(_ value: String) -> Date? {
            (try? Date(value, strategy: .iso8601)) ?? (try? Date(value, strategy: .iso8601.time(includingFractionalSeconds: true)))
        }
        guard current.id == id, current.revision == revision, current.state == "active", scope.contains(current),
              let expiry = date(current.expiresAt), let now = date(health.serverTime), expiry > now else {
            throw NetworkError.invalidResponse
        }
        return current
    }

    /// Explicit submission only. Do not retry on an uncertain response.
    public func sendDiscussion(_ review: InsightDiscussion, message: String, regularChatConfirmed: Bool,
                               providerStreamingEnabled: Bool) async throws -> CreateRunResponse {
        guard regularChatConfirmed, review.client === api,
              !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw NetworkError.invalidResponse }
        try review.verify()
        let checked = try await currentDiscussion(id: review.itemID, revision: review.revision,
                                                  scope: review.scope, preferredModel: review.model)
        guard checked.accountID == review.accountID, checked.model == review.model, checked.text == review.text,
              checked.preferencesRevision == review.preferencesRevision, checked.destination == review.destination else {
            throw NetworkError.invalidResponse
        }
        // Passing null explicitly prevents a project's default assistant from replacing GAIA.
        let payload: [String: JSONValue] = [
            "title": .string("Discuss an insight"), "model": .string(review.model), "fresh": .bool(false),
            "projectId": review.scope.projectId.map(JSONValue.string) ?? .null,
            "assistantId": review.scope.assistantId.map(JSONValue.string) ?? .null
        ]
        struct Conversation: Decodable {
            let id: String
            let userId: String
            let projectId: String?
            let assistantId: String?
            let fresh: Bool
            let model: String
        }
        try Task.checkCancellation()
        try review.verify()
        let chat: Conversation = try await api.requestJSON("/conversations", method: .POST, payload: payload)
        try review.verify()
        guard !chat.id.isEmpty, !chat.fresh, chat.userId == review.accountID, chat.model == review.model,
              chat.projectId == review.scope.projectId, chat.assistantId == review.scope.assistantId else {
            throw NetworkError.invalidResponse
        }
        let latest = try await activeDiscussionItem(review.itemID, revision: review.revision, scope: review.scope)
        guard try discussionText(latest.summary) == review.text else { throw NetworkError.invalidResponse }
        try Task.checkCancellation()
        try review.verify()
        let run = try await api.runs.createRun(.init(conversationId: chat.id, content: [.init(type: "text", text: message)],
            model: review.model, instructions: nil, tools: [], providerStreamingEnabled: providerStreamingEnabled))
        try review.verify()
        guard run.conversationId == chat.id, !run.runId.isEmpty else { throw NetworkError.invalidResponse }
        return run
    }

    public func continuity(scope: InsightScope = .personal) async throws -> InsightContinuity {
        var query: [URLQueryItem] = []
        if let project = scope.projectId { query.append(.init(name: "projectId", value: project)) }
        if let assistant = scope.assistantId { query.append(.init(name: "assistantId", value: assistant)) }
        let response: InsightContinuity.Response = try await ownerRequest(.getInsightContinuity, queryItems: query)
        return try response.bound(to: scope)
    }

    /// Sends exactly one owner command. After a conflict, refresh and ask the owner to review again.
    public func updateContinuity(_ change: InsightContinuityChange, on page: InsightContinuity) async throws -> InsightContinuity {
        let body = try change.payload(for: page)
        let response: InsightContinuity.Response = try await ownerRequest(.updateInsightContinuity, payload: body)
        return try response.bound(to: page.scope)
    }

    public func catchUp(scope: InsightScope = .personal) async throws -> InsightCatchUp {
        struct Page: Decodable {
            let items: [Insight]
            let lastVisitAt: String?
            let asOf: String
            let checkpoint: String?
            let remaining: Int
        }
        var query = [URLQueryItem]()
        if let project = scope.projectId { query.append(.init(name: "projectId", value: project)) }
        if let assistant = scope.assistantId { query.append(.init(name: "assistantId", value: assistant)) }
        let page: Page = try await ownerRequest(.getInsightCatchUp, queryItems: query)
        // Never acknowledge a filtered subset under the original batch checkpoint.
        guard page.items.count <= 30, page.remaining >= 0, Set(page.items.map(\.id)).count == page.items.count,
              page.items.allSatisfy({ scope.contains($0) && $0.state == "active" && !$0.id.isEmpty }) else {
            throw NetworkError.invalidResponse
        }
        return InsightCatchUp(scope: scope, items: page.items, lastVisitAt: page.lastVisitAt, asOf: page.asOf,
                              checkpoint: page.checkpoint, remaining: page.remaining)
    }

    /// Acknowledges exactly the batch shown. It never marks a card read or dismisses it.
    public func acknowledge(_ page: InsightCatchUp) async throws -> Int {
        struct Acknowledgement: Encodable {
            let projectId: String?
            let assistantId: String?
            let checkpoint: String
        }
        struct Receipt: Decodable { let reviewed: Int }
        guard let checkpoint = page.checkpoint, !checkpoint.isEmpty, !page.items.isEmpty else {
            throw NetworkError.invalidResponse
        }
        let body = Acknowledgement(projectId: page.scope.projectId, assistantId: page.scope.assistantId,
                                   checkpoint: checkpoint)
        let result: Receipt = try await ownerRequest(.acknowledgeInsightCatchUp, payload: body)
        return result.reviewed
    }

    /// Read-only comparison. No preference, review checkpoint or delivery changes.
    public func quiet(scope: InsightScope = .personal, preview: InsightDeliveryPreview? = nil) async throws -> InsightQuietReport {
        struct Request: Encodable {
            let projectId: String?
            let assistantId: String?
            let preview: InsightDeliveryPreview?
        }
        if let preview {
            if let limit = preview.dailyLimit, !(0...100).contains(limit) { throw NetworkError.invalidResponse }
            for time in [preview.quietStart, preview.quietEnd].compactMap({ $0 }) {
                guard time.utf8.count == 5, time.range(of: #"^([01][0-9]|2[0-3]):[0-5][0-9]$"#,
                                                       options: .regularExpression) != nil else {
                    throw NetworkError.invalidResponse
                }
            }
        }
        let body = Request(projectId: scope.projectId, assistantId: scope.assistantId, preview: preview)
        let report: InsightQuietReport = try await ownerRequest(.explainQuietInsights, payload: body)
        let reasons = report.reasons + (report.preview?.reasons ?? [])
        guard report.eligible >= 0, (report.preview?.eligible ?? 0) >= 0,
              reasons.allSatisfy({ (0...).contains($0.count) && !$0.label.isEmpty }),
              (preview == nil) == (report.preview == nil) else { throw NetworkError.invalidResponse }
        return report
    }

    public func evidence(_ id: String) async throws -> [InsightEvidence] {
        struct Response: Decodable { let evidence: [InsightEvidence] }
        let response: Response = try await ownerRequest(.getInsightEvidence(id: id))
        return response.evidence
    }

    public func feedback(_ action: InsightFeedback, on item: Insight, until: Date? = nil) async throws -> Insight {
        struct Change: Encodable {
            let revision: Int
            let action: String
            let until: String?
        }
        let change = Change(revision: item.revision, action: action.rawValue, until: until?.ISO8601Format())
        return try await ownerRequest(.recordInsightFeedback(id: item.id), payload: change)
    }

    public func respond(_ action: InsightResponseAction, on item: Insight) async throws -> Insight {
        guard let delivery = item.delivery else { throw NetworkError.invalidResponse }
        switch action {
        case .acknowledge where delivery.acknowledged,
             .protect where !delivery.canProtect || delivery.protected,
             .unprotect where !delivery.protected:
            throw NetworkError.invalidResponse
        default:
            return try await response(action.rawValue, on: item)
        }
    }

    /// Use only after associating an authenticated notification with the current user and alert.
    public func reportReceipt(notificationId: String, on item: Insight) async throws -> Insight {
        guard let id = UUID(uuidString: notificationId),
              let latest = item.delivery?.notificationId, UUID(uuidString: latest) == id else {
            throw NetworkError.invalidResponse
        }
        return try await response("received", on: item, notificationId: latest)
    }

    private func response(_ action: String, on item: Insight, notificationId: String? = nil) async throws -> Insight {
        struct Response: Encodable {
            let action: String
            let revision: Int
            let notificationId: String?
        }
        guard item.state == "active" else { throw NetworkError.invalidResponse }
        let payload = Response(action: action, revision: item.revision, notificationId: notificationId)
        let result: Insight = try await ownerRequest(.respondToInsightAlert(id: item.id), payload: payload)
        guard result.id == item.id, result.revision >= item.revision,
              result.projectId == item.projectId, result.assistantId == item.assistantId else {
            throw NetworkError.invalidResponse
        }
        return result
    }

    public func refresh(scope: InsightScope = .personal) async throws -> Int {
        struct Response: Decodable { let queued: Int }
        let response: Response = try await ownerRequest(.refreshInsights, payload: scope)
        return response.queued
    }

    public func clearHistory() async throws -> Int {
        struct Response: Decodable { let cleared: Int }
        let response: Response = try await ownerRequest(.clearInsightHistory)
        return response.cleared
    }

    public func previewHistory(revision: Int, scope: InsightScope = .personal) async throws -> InsightHistoryPreview {
        struct Response: Decodable {
            let previewId: String
            let expiresAt: String
            let items: [InsightHistoryPreview.Item]
        }
        let request = HistoryRequest(revision: revision, scope: scope)
        let response: Response = try await ownerRequest(.previewInsightHistory, payload: request)
        guard !response.previewId.isEmpty, Set(response.items.map(\.id)).count == response.items.count else {
            throw NetworkError.invalidResponse
        }
        return InsightHistoryPreview(id: response.previewId, revision: revision, scope: scope,
                                     expiresAt: response.expiresAt, items: response.items)
    }

    /// Send only IDs explicitly selected from this exact preview, in the order shown.
    public func importHistory(_ preview: InsightHistoryPreview, selected: Set<String>) async throws -> Int {
        let ids = preview.items.map(\.id).filter { selected.contains($0) }
        guard !ids.isEmpty, ids.count == selected.count else { throw NetworkError.invalidResponse }
        struct Response: Decodable { let imported: Int }
        let request = HistoryRequest(revision: preview.revision, scope: preview.scope, previewId: preview.id, ids: ids)
        let response: Response = try await ownerRequest(.importInsightHistory, payload: request)
        return response.imported
    }

    private struct HistoryRequest: Encodable {
        let revision: Int
        let projectId: String?
        let assistantId: String?
        let previewId: String?
        let ids: [String]?

        init(revision: Int, scope: InsightScope, previewId: String? = nil, ids: [String]? = nil) {
            self.revision = revision
            projectId = scope.projectId
            assistantId = scope.assistantId
            self.previewId = previewId
            self.ids = ids
        }
    }

    public func preview(_ action: String, on item: Insight, reminderTiming: InsightReminderTiming? = nil,
                        remindAt: Date? = nil) async throws -> InsightActionPreview {
        struct Request: Encodable {
            let action: String
            let revision: Int
            let reminderTiming: InsightReminderTiming?
            let remindAt: String?
        }
        guard reminderTiming == nil || action == "create_reminder",
              (reminderTiming == .custom) == (remindAt != nil),
              reminderTiming?.requiresDeadline != true || item.confirmedDueAt != nil else {
            throw NetworkError.invalidResponse
        }
        return try await ownerRequest(.previewInsightAction(id: item.id),
                                         payload: Request(action: action, revision: item.revision,
                                                          reminderTiming: reminderTiming, remindAt: remindAt?.ISO8601Format()))
    }

    /// Call only after the owner has reviewed the exact preview for this revision.
    public func confirm(_ preview: InsightActionPreview, on item: Insight) async throws -> InsightActionReceipt {
        struct Request: Encodable {
            let previewId: String
            let revision: Int
        }
        return try await ownerRequest(.confirmInsightAction(id: item.id),
                                         payload: Request(previewId: preview.id, revision: item.revision))
    }

    /// Claims at most one generic offer for an eligible, authenticated live session.
    public func voiceOffer(conversationId: String, sessionId: String) async throws -> String? {
        struct Response: Decodable { let announcement: String? }
        let response: Response = try await ownerRequest(
            .requestInsightOffer, payload: ["conversationId": conversationId, "sessionId": sessionId])
        return response.announcement
    }

    /// Claim one private offer. On older servers omit the capability flag entirely.
    public func callOffer(conversationId: String, sessionId: String, spokenBriefings: Bool) async throws -> InsightCallOffer? {
        struct Request: Encodable {
            let conversationId: String
            let sessionId: String
            let briefing: Bool?
        }
        let payload = Request(conversationId: conversationId, sessionId: sessionId, briefing: spokenBriefings ? true : nil)
        let response: InsightVoiceResponse
        do {
            response = try await ownerRequest(.requestInsightOffer, payload: payload)
        } catch NetworkError.httpError(statusCode: 400, message: _) where spokenBriefings,
                NetworkError.apiError(statusCode: 400, message: _, code: _) where spokenBriefings {
            // Legacy, strict request decoders reject the capability before reserving an alert.
            // Never retry a timeout, malformed reply, denial or an uncertain write.
            try Task.checkCancellation()
            return try await callOffer(conversationId: conversationId, sessionId: sessionId, spokenBriefings: false)
        }
        return try response.offer(conversationId: conversationId, sessionId: sessionId, enabled: spokenBriefings)
    }

    /// Submit the owner's decision for the original conversation and call. Never retry an uncertain response.
    public func answerBriefing(_ offer: InsightVoiceBriefing, answer: InsightVoiceBriefing.Answer) async throws -> String? {
        let request = ["conversationId": offer.conversationId, "sessionId": offer.sessionId,
                       "offerId": offer.offerId, "answer": answer.rawValue]
        let response: InsightVoiceResponse = try await ownerRequest(.requestInsightOffer, payload: request)
        return try response.details(for: answer)
    }

    // Generated operations keep the owner-only authentication policy in sync with the contract.
    private func ownerRequest<Result: Decodable>(_ operation: GaiaOperation, queryItems: [URLQueryItem] = [],
                                                 body: Data? = nil) async throws -> Result {
        guard operation.access == .bearer else { throw NetworkError.missingBearerToken }
        let (data, _) = try await api.perform(operation, query: queryItems, body: body)
        guard !data.isEmpty else { throw NetworkError.noData }
        return try api.decode(Result.self, from: data)
    }

    private func ownerRequest<Payload: Encodable, Result: Decodable>(
        _ operation: GaiaOperation, payload: Payload
    ) async throws -> Result {
        try await ownerRequest(operation, body: api.encode(payload))
    }
}
