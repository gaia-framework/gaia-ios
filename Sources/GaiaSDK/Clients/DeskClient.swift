import CryptoKit
import Foundation

public extension GaiaClient {
    var desk: DeskClient { DeskClient(api: self) }
}

public enum DeskDecision: String, Encodable, Sendable {
    case approve, cancel
}

public enum DeskError: Error, Equatable {
    case invalidInput, staleReview, unavailable
}

/// Human-session operations only. A response to an uncertain submission must be checked by id.
public struct DeskClient: Sendable {
    private let api: GaiaClient
    private let verify: @Sendable () throws -> Void

    fileprivate init(api: GaiaClient) {
        self.api = api
        verify = api.cancellationCheck()
    }

    public func snapshot() async throws -> DeskSnapshot {
        try await request(.listDesk)
    }

    public func search(_ source: DeskSource, provider: DeskProvider, account: String, query: String) async throws -> DeskSearchResult {
        struct Search: Encodable {
            let source: DeskSource
            let provider: DeskProvider
            let providerAccountId: String
            let query: String
        }
        try verify()
        guard provider != .local, !account.isEmpty else { throw DeskError.invalidInput }
        let payload = Search(source: source, provider: provider, providerAccountId: account, query: query)
        return try await request(.searchDesk, body: api.encode(payload))
    }

    /// Resolve a single original on demand. Never open URLs taken from message content.
    public func messageLink(provider: DeskProvider, account: String, messageID: String) async throws -> URL {
        let reference = DeskMessageReference(provider: provider, providerAccountId: account, messageId: messageID)
        guard reference.valid else { throw DeskError.invalidInput }
        let response: DeskMessageLinkResponse = try await request(.getDeskMessageLink, body: api.encode(reference))
        guard let link = response.readURL(for: reference) else { throw NetworkError.invalidResponse }
        return link
    }

    public func prepare(_ input: DeskInput) async throws -> DeskItem {
        try verify()
        guard input.canPrepare else { throw DeskError.invalidInput }
        let item: DeskItem = try await request(.prepareDesk, body: api.encode(input))
        guard item.matchesPreparation(input) else { throw NetworkError.invalidResponse }
        return item
    }

    public func item(_ id: String) async throws -> DeskItem {
        guard UUID(uuidString: id) != nil else { throw NetworkError.invalidURL }
        let item: DeskItem = try await request(.getDeskItem(id: id))
        guard item.id == id else { throw NetworkError.invalidResponse }
        return item
    }

    /// Compare mailbox revisions without requesting the current body or granting permission to send.
    public func checkDraft(_ item: DeskItem) async throws -> DeskDraftStatus {
        struct Response: Decodable { let status: DeskDraftStatus }
        guard item.status == "completed", item.input.kind == .draft, item.input.provider != .local,
              UUID(uuidString: item.id) != nil else { throw DeskError.invalidInput }
        let result: Response = try await request(.checkDeskDraft(id: item.id), body: Data("{}".utf8))
        return result.status
    }

    /// The user must have viewed this exact item. A second client may have changed it meanwhile.
    public func decide(_ decision: DeskDecision, reviewed: DeskItem) async throws -> DeskItem {
        struct Choice: Encodable {
            let decision: DeskDecision
            let revision: Int
            let digest: String
            let reviewVersion = 1
        }
        guard reviewed.status == "pending", reviewed.revision > 0, !reviewed.digest.isEmpty,
              decision == .cancel || reviewed.reviewable(at: Date()) else { throw DeskError.unavailable }
        if decision == .approve, let id = reviewed.input.attachmentId {
            let document = try await item(id)
            guard reviewed.includesAttachment(document) else { throw DeskError.staleReview }
        }
        if decision == .approve, reviewed.input.provider != .local, let id = reviewed.input.sourceDocumentId {
            let original = try await item(id)
            guard reviewed.copiesOriginal(original) else { throw DeskError.staleReview }
        }
        let current = try await item(reviewed.id)
        try Task.checkCancellation()
        try verify()
        guard current == reviewed, decision == .cancel || current.reviewable(at: Date()) else {
            throw DeskError.staleReview
        }
        let choice = Choice(decision: decision, revision: reviewed.revision, digest: reviewed.digest)
        let response: DeskItem = try await request(.decideDesk(id: reviewed.id), body: api.encode(choice))
        guard response.confirms(decision, for: reviewed) else { throw NetworkError.invalidResponse }
        return response
    }

    public func download(_ item: DeskItem) async throws -> Data {
        try verify()
        guard item.downloadable, let proof = item.attachmentProof else { throw DeskError.unavailable }
        guard UUID(uuidString: item.id) != nil else { throw NetworkError.invalidURL }
        let request = try authorizedRequest(.downloadDeskDocument(id: item.id))
        let (bytes, _) = try await api.loadStream(request, verify: verify)
        defer { bytes.task.cancel() }
        var data = Data(capacity: proof.length)
        for try await byte in bytes {
            guard data.count < proof.length else { throw NetworkError.invalidResponse }
            data.append(byte)
        }
        try Task.checkCancellation()
        try verify()
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard data.count == proof.length, digest == proof.sha256 else { throw NetworkError.invalidResponse }
        return data
    }

    public func mailBriefings() async throws -> [MailBriefing] {
        struct Response: Decodable { let items: [MailBriefing] }
        let response: Response = try await request(.listMailBriefings)
        return response.items
    }

    /// Start one private count-only check for an explicitly chosen mailbox after owner confirmation.
    public func scheduleMailBriefing(provider: DeskProvider, account: String, timeZone: String,
                                     localTime: String, lookbackHours: Int, weekdaysOnly: Bool) async throws -> MailBriefing {
        struct Schedule: Encodable {
            let provider: DeskProvider
            let providerAccountId: String
            let timeZone: String
            let localTime: String
            let lookbackHours: Int
            let weekdaysOnly: Bool
        }
        guard provider != .local, !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              [12, 24].contains(lookbackHours), InsightTimeZone.resolve(timeZone) != nil,
              localTime.utf8.count == 5,
              localTime.range(of: #"^(?:[01][0-9]|2[0-3]):[0-5][0-9]$"#, options: .regularExpression) != nil
        else { throw DeskError.invalidInput }
        let payload = Schedule(provider: provider, providerAccountId: account, timeZone: timeZone,
                               localTime: localTime, lookbackHours: lookbackHours, weekdaysOnly: weekdaysOnly)
        let result: MailBriefing = try await request(.scheduleMailBriefing, body: api.encode(payload))
        guard UUID(uuidString: result.id) != nil, result.status == "scheduled",
              result.provider == provider, result.providerAccountId == account, result.timeZone == timeZone,
              result.localTime == localTime, result.lookbackHours == lookbackHours, result.weekdaysOnly == weekdaysOnly
        else { throw NetworkError.invalidResponse }
        return result
    }

    public func cancelMailBriefing(_ item: MailBriefing) async throws {
        struct Response: Decodable { let cancelled: Bool }
        guard UUID(uuidString: item.id) != nil else { throw DeskError.invalidInput }
        let result: Response = try await request(.cancelMailBriefing(id: item.id))
        guard result.cancelled else { throw NetworkError.invalidResponse }
    }

    /// Personal Insights follow-ups are chosen by the owner from a read-enabled mailbox.
    public func mailFollowUps() async throws -> [MailFollowUp] {
        struct Response: Decodable { let items: [MailFollowUp] }
        let response: Response = try await request(.listMailFollowUps)
        return response.items
    }

    public func followUp(on sent: DeskEntry, provider: DeskProvider, account: String,
                         due: Date, timeZone: String) async throws -> MailFollowUp {
        struct Payload: Encodable {
            let provider: DeskProvider
            let providerAccountId: String
            let messageId: String
            let version: String
            let expectedEmail: String
            let dueAt: String
            let timeZone: String
        }
        guard sent.canTrackReply, let address = sent.followUpEmail, let version = sent.version,
              provider != .local, !account.isEmpty, InsightTimeZone.resolve(timeZone) != nil,
              due.timeIntervalSinceNow <= 90 * 86_400, due > Date()
        else { throw DeskError.invalidInput }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let body = Payload(provider: provider, providerAccountId: account, messageId: sent.id, version: version,
                           expectedEmail: address, dueAt: formatter.string(from: due), timeZone: timeZone)
        let result: MailFollowUp = try await request(.followMail, body: api.encode(body))
        guard UUID(uuidString: result.id) != nil, result.status == "waiting",
              result.provider == provider, result.providerAccountId == account,
              result.messageId == sent.id, result.expectedEmail == address,
              result.dueAt == body.dueAt, result.timeZone == timeZone else { throw NetworkError.invalidResponse }
        return result
    }

    public func cancelMailFollowUp(_ item: MailFollowUp) async throws {
        struct Response: Decodable { let cancelled: Bool }
        guard UUID(uuidString: item.id) != nil else { throw DeskError.invalidInput }
        let result: Response = try await request(.cancelMailFollowUp(id: item.id))
        guard result.cancelled else { throw NetworkError.invalidResponse }
    }

    private func authorizedRequest(_ operation: GaiaOperation, body: Data? = nil) throws -> URLRequest {
        try Task.checkCancellation()
        try verify()
        guard operation.access == .bearer else { throw NetworkError.missingBearerToken }
        let request = try api.operationRequest(operation, query: [], headers: [:], body: body)
        // A sign-in can change during bearer lookup. Check the original Desk session
        // again after the credential is attached, before sending any private data.
        try Task.checkCancellation()
        try verify()
        return request
    }

    private func request<T: Decodable>(_ operation: GaiaOperation, body: Data? = nil) async throws -> T {
        let request = try authorizedRequest(operation, body: body)
        let (data, response) = try await api.loadData(request, verify: verify)
        _ = try api.validate(response: response, data: data)
        return try api.decode(T.self, from: data)
    }
}

extension DeskItem {
    /// The preparation endpoint trims single-line fields and moves the revision into the envelope.
    func matchesPreparation(_ request: DeskInput) -> Bool {
        let readOnly = request.kind == .summary || request.kind == .compare
        guard UUID(uuidString: id) != nil, request.id == nil || request.id == id,
              revision > 0, revision - 1 == (request.revision ?? 0),
              status == (readOnly ? "completed" : "pending") else { return false }

        var expected = request
        expected.id = nil
        expected.revision = nil
        expected.title = request.title.trimmingCharacters(in: .whitespacesAndNewlines)
        expected.phone = request.phone?.trimmingCharacters(in: .whitespacesAndNewlines)
        expected.alias = request.alias?.trimmingCharacters(in: .whitespacesAndNewlines)
        expected.relationship = request.relationship?.trimmingCharacters(in: .whitespacesAndNewlines)
        expected.replySubject = request.replySubject?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Older editors can omit a saved nickname's link. The server retains it on contact updates.
        if request.kind == .contact, request.provider == .local, request.resourceId != nil,
           request.recipientSources == nil, input.canPrepare {
            expected.recipientSources = input.recipientSources
        }
        return input == expected
    }

    /// Only the outcome and retention deadline can change after a decision.
    func confirms(_ decision: DeskDecision, for reviewed: DeskItem) -> Bool {
        guard id == reviewed.id, revision == reviewed.revision, digest == reviewed.digest,
              createdAt == reviewed.createdAt, input == reviewed.input, details == reviewed.details else { return false }
        switch decision {
        case .cancel: return status == "cancelled"
        case .approve: return ["completed", "failed", "unknown", "dispatching"].contains(status)
        }
    }
}
