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

    func testProjectPresetsCannotLeakIntoGlobalOrOtherProjectSelections() throws {
        let payload = #"""
        {"enabled":true,"messaging":true,"coordinationVersion":1,"presets":[
            {"id":"one","name":"Core","revision":1,"roles":[]},
            {"id":"two","name":"Local","revision":2,"roles":[],"projectId":"p"}
        ]}
        """#
        let catalog = try JSONDecoder().decode(AgentTeamCatalog.self, from: Data(payload.utf8))
        XCTAssertEqual(catalog.availablePresets(projectId: nil).map(\.id), ["one"])
        XCTAssertEqual(catalog.availablePresets(projectId: "p").map(\.id), ["one", "two"])
        XCTAssertEqual(catalog.availablePresets(projectId: "other").map(\.id), ["one"])
    }

    func testAllPeerMessageCategoriesPreserveContentAndUnknownKinds() throws {
        let known = ["info", "question", "answer", "blocker", "handoff", "review", "broadcast", "assistance"]
        XCTAssertEqual(Set(AgentTeamNote.Kind.allCases.map(\.rawValue)), Set(known))
        let text = String(repeating: "a", count: 4000)
        for kind in known + ["future-kind"] {
            let data = try JSONSerialization.data(withJSONObject: [
                "kind": kind, "id": "test", "from": "one", "to": "two", "text": text, "createdAt": "now"
            ])
            let note = try JSONDecoder().decode(AgentTeamNote.self, from: data)
            XCTAssertEqual(note.kind, kind)
            XCTAssertEqual(note.category?.rawValue, known.contains(kind) ? kind : nil)
            XCTAssertEqual(note.text, text)
        }
    }

    func testAttemptPreservesReviewedRevisions() throws {
        let json = #"""
        {"attempt":2,"subagentId":"qa","childRunId":"child","status":"completed",
         "revision":5,"inputs":[],"prerequisites":[{"key":"summary","revision":3}],
         "requirements":{"maxRequests":5},"resultTruncated":true}
        """#
        let attempt = try JSONDecoder().decode(AgentTeamAttempt.self, from: Data(json.utf8))
        XCTAssertEqual(attempt.revision, 5)
        XCTAssertEqual(attempt.prerequisites?.first?.revision, 3)
        XCTAssertEqual(attempt.requirements?.maxRequests, 5)
        XCTAssertEqual(attempt.resultTruncated, true)
    }

    func testTaskContractAndSnapshotMatchWireFormat() throws {
        let json = #"{"maxRequests":10,"resultSchema":{"type":"object","properties":{"summary":{"type":"string"}},"required":["summary"]}}"#
        let contract = try JSONDecoder().decode(AgentTeamRequirements.self, from: Data(json.utf8))
        let schema = AgentTeamResultSchema(properties: ["summary": .init(type: "string")], required: ["summary"])
        XCTAssertEqual(contract.resultSchema, schema)
        XCTAssertEqual(contract.maxRequests, 10)
        let task = AgentTeamTaskSpec(key: "note", role: "worker", instructions: "Summarize", acceptance: "Inspect",
                                     dependsOn: [], maxRequests: 10, resultSchema: schema)
        let encoded = try JSONEncoder().encode(task)
        XCTAssertEqual(try JSONDecoder().decode(AgentTeamRequirements.self, from: encoded), contract)
    }

    func testOwnerSelectsToolCapableFallbacksByCanonicalID() async throws {
        let choices = try await gaia.agentTeams.availableFallbackModels()
        XCTAssertEqual(choices.map(\.id), ["vendor/a", "vendor/b"])
        XCTAssertNil(AgentTeamTemplate(shareKnowledge: true).shareKnowledge)
        XCTAssertNil(AgentTeamTemplate(projectId: " ", shareKnowledge: true).shareKnowledge)
        XCTAssertFalse(AgentTeamRole.validFallbackID(String(repeating: "x", count: 256)))
    }

    func testTemplateWritesAreFlatRevisionBoundAndPreserveContracts() async throws {
        let roles = [AgentTeamRole(key: "qa", name: "QA", subagentId: "discard", fallbackModels: ["vendor/b", "vendor/a"])]
        XCTAssertNil(AgentTeamPlan(objective: "Audit", roles: roles, tasks: []).roles.first?.fallbackModels)
        XCTAssertNil(AgentTeamEdit(expectedRevision: 1, roles: roles).roles?.first?.fallbackModels)
        let task = AgentTeamTaskSpec(key: "inspect", role: "qa", instructions: "Run", acceptance: "Verify", dependsOn: [],
                                    requiredFindings: ["summary"], requiredArtifacts: ["report"],
                                    resources: ["fixture"], readResources: ["sample"], independentReview: true, maxAttempts: 2, maxRequests: 9,
                                    resultSchema: .init(properties: ["summary": .init(type: "string"),
                                                                     "count": .init(type: "integer")], required: ["count"]))
        let template = AgentTeamTemplate(strategy: "hybrid", strictRoles: true, tasks: [task], objective: "Verify",
                                         projectId: "project", shareKnowledge: true)
        let preset = try await gaia.agentTeams.updatePreset(
            id: "saved", name: "Quality", roles: roles, template: template, expectedRevision: 1, operationKey: "replace")
        XCTAssertEqual(preset.revision, 2)
        XCTAssertEqual(preset.strategy, template.strategy)
        XCTAssertEqual(preset.strictRoles, true)
        XCTAssertEqual(preset.tasks, [task])
        XCTAssertEqual(preset.shareKnowledge, true)
        XCTAssertEqual(preset.roles.first?.fallbackModels, ["vendor/b", "vendor/a"])
        let finding = AgentTeamFinding(key: "summary", text: "Ready", artifactKeys: ["report"])
        let encoded = try JSONEncoder().encode(finding)
        XCTAssertEqual(try JSONDecoder().decode(AgentTeamFinding.self, from: encoded).artifactKeys, ["report"])
        let legacy = try await gaia.workflows.availableTeams(projectId: nil)
        XCTAssertTrue(legacy.isEmpty)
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
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return XCTFail("Expected a URL") }
        let key = request.value(forHTTPHeaderField: "Idempotency-Key")
        let data = payload()
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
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
        case ("GET", "/api/v1/models"):
            response = #"""
            {"models":[
              {"id":"vendor/a","provider":"vendor","name":"A","supportsTools":true},
              {"id":"vendor/a","provider":"vendor","name":"A2","supportsTools":true},
              {"id":"vendor/no-tools","provider":"vendor","name":"No tools","supportsTools":false},
              {"id":"vendor/b","provider":"vendor","name":"B","supportsTools":true},
              {"id":"vendor/unknown","provider":"vendor","name":"No flag"},
              {"id":"vendor/bad name","provider":"vendor","name":"Bad ID","supportsTools":true}]}
            """#
        case ("GET", "/api/v1/agent-teams"):
            response = #"{"enabled":true,"messaging":false,"presets":[],"limits":{"maxTasks":12,"maxDependencies":20,"maxAttempts":3,"maxNotes":4,"messaging":false}}"#
        case ("PUT", "/api/v1/agent-teams/saved"):
            let order = #""properties":{"count":{"type":"integer"},"summary":{"type":"string"}}"#
            XCTAssertTrue(String(decoding: data, as: UTF8.self).contains(order))
            XCTAssertEqual(key, "replace")
            XCTAssertEqual(body?["expectedRevision"] as? Int, 1)
            XCTAssertNil(body?["template"])
            XCTAssertNil((body?["roles"] as? [[String: Any]])?.first?["subagentId"])
            var result = body ?? [:]
            result["id"] = "saved"
            result["revision"] = 2
            response = String(decoding: (try? JSONSerialization.data(withJSONObject: result)) ?? Data(), as: UTF8.self)
        case ("POST", "/api/v1/agent-teams"):
            XCTAssertNil(body?["strategy"])
            XCTAssertNil(body?["shareKnowledge"])
            XCTAssertNil((body?["roles"] as? [[String: Any]])?.first?["fallbackModels"])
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

    override func stopLoading() { /* The fixture owns no transport to cancel. */ }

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
