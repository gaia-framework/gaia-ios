import Foundation
import GaiaSDK
import XCTest

final class AgentTeamsTests: XCTestCase {
    private var gaia: GaiaClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TeamTransport.self]
        return GaiaClient(endpoint: URL(string: "https://teams.invalid/api/v1")!,
                          session: URLSession(configuration: config)) { _ in "test-owner" }
    }

    func testSavedChatKeepsTeamSelectionAndCanRestoreAssistantInheritance() async throws {
        let chats = gaia.conversations
        try await chats.updateDelegation(chatId: "team", delegation: .init(enabled: true, mode: "team", teamId: "quality"))
        try await chats.updateDelegation(chatId: "standard", delegation: .init(enabled: true))
        try await chats.updateDelegation(chatId: "inherit", delegation: nil)
    }

    func testDelegationPreservesStandardPolicyAndUnknownModes() throws {
        let encoder = JSONEncoder()
        XCTAssertEqual(String(decoding: try encoder.encode(DelegationSettings(enabled: true)), as: UTF8.self),
                       #"{"enabled":true}"#)
        let future = Data(#"{"enabled":true,"mode":"future","teamId":"reserved"}"#.utf8)
        let value = try JSONDecoder().decode(DelegationSettings.self, from: future)
        XCTAssertFalse(value.usesTeam)
        XCTAssertEqual(value.mode, "future")
        XCTAssertEqual(value.teamId, "reserved")
        let team = DelegationSettings(enabled: true, mode: "team", teamId: "quality")
        let roundTrip = try JSONDecoder().decode(DelegationSettings.self, from: encoder.encode(team))
        XCTAssertTrue(roundTrip.usesTeam)
        XCTAssertEqual(roundTrip.teamId, "quality")
    }

    func testPresetDoesNotCopyWorkersAndReviewUsesTheExactAttempt() async throws {
        let api = gaia.agentTeams
        let catalog = try await api.catalog()
        XCTAssertTrue(catalog.enabled)
        XCTAssertEqual(catalog.limits?.maxTasks, 12)
        let preset = try await api.createPreset(
            name: "Quality", roles: [AgentTeamRole(key: "qa", name: "Tester", subagentId: "old", bindingRevision: 7)],
            operationKey: "preset")
        XCTAssertEqual(preset.revision, 1)
        let input = AgentTeamInput(taskKey: "A", revision: 3, findingKey: "sample")
        let receipt = try await api.assign(
            rootRunId: "parent", key: "B",
            assignment: .init(expectedTaskRevision: 2, expectedBindingRevision: 1, inputs: [input]),
            operationKey: "assign")
        let review = AgentTeamReview(expectedTaskRevision: 4, attempt: receipt.attempt, childRunId: receipt.childRunId,
                                     decision: .accept, reason: "Verified", findings: [.init(key: "test", text: "Passed")])
        let board = try await api.decide(rootRunId: "parent", key: "B", review: review, operationKey: "review")
        XCTAssertEqual(board.sequence, 9)
        let page = try await api.events(rootRunId: "parent", after: 8, limit: 10)
        XCTAssertEqual(page.items.first?.sequence, 9)
        XCTAssertEqual(page.items.first?.attempt, 1)
        XCTAssertEqual(page.items.first?.childRunId, "child")
        try await api.deletePreset(id: "q", expectedRevision: 1, operationKey: "remove")
    }
}

private final class TeamTransport: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return XCTFail("Expected a URL") }
        let key = request.value(forHTTPHeaderField: "Idempotency-Key")
        let body = (try? JSONSerialization.jsonObject(with: payload())) as? [String: Any]
        let response: String
        switch (request.httpMethod, url.path) {
        case ("PUT", "/api/v1/conversations/team"):
            let policy = body?["delegation"] as? [String: Any]
            XCTAssertEqual(policy?["enabled"] as? Bool, true)
            XCTAssertEqual(policy?["mode"] as? String, "team")
            XCTAssertEqual(policy?["teamId"] as? String, "quality")
            response = ""
        case ("PUT", "/api/v1/conversations/standard"):
            XCTAssertEqual(body?["delegation"] as? [String: Bool], ["enabled": true])
            response = ""
        case ("PUT", "/api/v1/conversations/inherit"):
            XCTAssertTrue(body?["delegation"] is NSNull)
            response = ""
        case ("GET", "/api/v1/agent-teams"):
            response = #"{"enabled":true,"messaging":false,"presets":[],"limits":{"maxTasks":12,"maxDependencies":20,"maxAttempts":3,"maxNotes":4,"messaging":false}}"#
        case ("POST", "/api/v1/agent-teams"):
            XCTAssertEqual(key, "preset")
            let role = (body?["roles"] as? [[String: Any]])?.first
            XCTAssertEqual(role?["name"] as? String, "Tester")
            XCTAssertNil(role?["bindingRevision"])
            XCTAssertNil(role?["subagentId"])
            response = #"{"id":"q","name":"Quality","revision":1,"roles":[{"key":"qa","name":"Tester"}]}"#
        case ("POST", "/api/v1/runs/parent/team/tasks/B/attempts"):
            XCTAssertEqual(key, "assign")
            XCTAssertEqual((body?["inputs"] as? [[String: Any]])?.first?["findingKey"] as? String, "sample")
            response = #"{"key":"B","revision":3,"attempt":1,"subagentId":"agent","childRunId":"child"}"#
        case ("POST", "/api/v1/runs/parent/team/tasks/B/decisions"):
            XCTAssertEqual(key, "review")
            XCTAssertEqual(body?["expectedTaskRevision"] as? Int, 4)
            XCTAssertEqual(body?["childRunId"] as? String, "child")
            XCTAssertEqual(body?["attempt"] as? Int, 1)
            response = #"{"rootRunId":"parent","objective":"Fix","status":"active","revision":7,"sequence":9,"roles":[],"tasks":[],"notes":[]}"#
        case ("GET", "/api/v1/runs/parent/team/events"):
            XCTAssertEqual(url.query, "after=8&limit=10")
            response = #"{"items":[{"sequence":9,"revision":7,"kind":"accepted","actor":"owner","createdAt":"now","attempt":1,"childRunId":"child"}]}"#
        case ("DELETE", "/api/v1/agent-teams/q"):
            XCTAssertEqual(key, "remove")
            XCTAssertEqual(url.query, "expectedRevision=1")
            response = ""
        default:
            XCTFail("Unexpected Agent Teams path")
            response = "{}"
        }
        let status = response.isEmpty ? 204 : 200
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                                               headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private func payload() -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 1024)
        var result = Data()
        while stream.hasBytesAvailable {
            let count = stream.read(&bytes, maxLength: bytes.count)
            guard count > 0 else { break }
            result.append(contentsOf: bytes.prefix(count))
        }
        return result
    }
}
