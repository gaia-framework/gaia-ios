import Foundation
import GaiaSDK
import XCTest

private final class MemoryTransport: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
        let body: String
        switch (request.httpMethod, url.path) {
        case ("GET", "/api/v1/memories/chat-default"): body = #"{"fresh":false}"#
        case ("PUT", "/api/v1/memories/chat-default"): body = #"{"fresh":true}"#
        case ("POST", "/api/v1/memories/organize"): body = #"{"queued":2}"#
        case ("GET", "/api/v1/memories/learning"): body = #"{"enabled":true,"available":true}"#
        case ("GET", "/api/v1/memories/learned"):
            body = #"{"memories":[{"id":"procedure","kind":"procedural","state":"verified","quote":"Fixed staging.","verification":"TLS passed.","conversationId":"c","messageId":"m","projectId":null,"observedAt":1,"pinned":false,"basis":"owner_statement","actions":[]}]}"#
        case ("PATCH", "/api/v1/memories/learned/procedure"): body = #"{"id":"procedure"}"#
        default: return XCTFail("Unexpected memory request")
        }
        client?.urlProtocol(self,didReceive: HTTPURLResponse(url: url,statusCode: 200,httpVersion: nil,headerFields: ["Content-Type":"application/json"])!,cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self,didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
}
final class MemoryLearningTests: XCTestCase {
    func testFreshDefaultAgainstLocalBackend() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["GAIA_MEMORY_FIXTURE_API"] else {
            throw XCTSkip("Run the Framework fresh-clients acceptance fixture to supply a disposable backend.")
        }
        let endpoint = try XCTUnwrap(URL(string: address))
        guard endpoint.scheme == "http", endpoint.host == "127.0.0.1" else {
            XCTFail("Expected the loopback acceptance fixture")
            return
        }
        let token = try XCTUnwrap(environment["GAIA_MEMORY_FIXTURE_TOKEN"])
        let client = GaiaClient(endpoint: endpoint, apiKey: "", session: URLSession(configuration: .ephemeral)) { _ in token }
        let service = MemoryService(apiClient: client)
        let initial = try await service.chatDefault()
        let changed = try await service.setChatDefault(!initial.fresh)
        XCTAssertEqual(changed.fresh, !initial.fresh)
        let readBack = try await service.chatDefault()
        XCTAssertEqual(readBack.fresh, changed.fresh)
        let conversations = ConversationsClient(apiClient: client)
        let model = environment["GAIA_MEMORY_FIXTURE_MODEL"] ?? "openai/gpt-5.4-mini"
        let inherited = try await conversations.createConversation(title: "Apple inherited default", model: model)
        let override = try await conversations.createConversation(title: "Apple explicit override", model: model, fresh: initial.fresh)
        let inheritedAgain = try await conversations.fetchChat(chatId: inherited.id)
        let overrideAgain = try await conversations.fetchChat(chatId: override.id)
        XCTAssertEqual(inheritedAgain.fresh, changed.fresh)
        XCTAssertEqual(overrideAgain.fresh, initial.fresh)
        try await conversations.updateFresh(chatId: override.id, fresh: changed.fresh)
        let edited = try await conversations.fetchChat(chatId: override.id)
        XCTAssertEqual(edited.fresh, changed.fresh)
        let restored = try await service.setChatDefault(initial.fresh)
        XCTAssertEqual(restored.fresh, initial.fresh)
        if let sourceChat = environment["GAIA_MEMORY_FIXTURE_SOURCE_CHAT"] {
            let page = try await service.learnedMemories()
            let item = try XCTUnwrap(page.memories.first { $0.conversationId == sourceChat && $0.kind == "user_model" })
            try await service.changeLearnedMemory(item.id, pinned: true)
            let pinned = try await service.learnedMemories()
            XCTAssertTrue(pinned.memories.contains { $0.id == item.id && $0.pinned })
            let correction = "I prefer laminated star charts for my telescope."
            try await service.changeLearnedMemory(item.id, content: correction)
            let correctedPage = try await service.learnedMemories()
            let corrected = try XCTUnwrap(correctedPage.memories.first { $0.quote == correction && $0.supersededAt == nil })
            try await service.forgetLearnedMemory(corrected.id)
            let finalPage = try await service.learnedMemories()
            XCTAssertFalse(finalPage.memories.contains { $0.id == corrected.id })
        }
    }

    func testInspectAndPin() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MemoryTransport.self]
        let client = GaiaClient(endpoint: URL(string: "https://memory.test/api/v1")!, apiKey: "",session: URLSession(configuration: config)) { _ in "fixture" }
        let service = MemoryService(apiClient: client)
        for scope in [nil, "c8a84dd8-b00a-4888-9f0c-49a34abb6bf9"] {
            let queued = try await service.organize(projectId: scope)
            XCTAssertEqual(queued,2)
        }
        let initial = try await service.chatDefault()
        XCTAssertFalse(initial.fresh)
        let changed = try await service.setChatDefault(true)
        XCTAssertTrue(changed.fresh)
        let preference = try await service.learningPreference()
        XCTAssertTrue(preference.enabled)
        let items = try await service.learnedMemories().memories
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.kind,"procedural")
        let receipt = try await service.changeLearnedMemory(item.id,pinned:true)
        XCTAssertEqual(receipt,item.id)
    }
}
