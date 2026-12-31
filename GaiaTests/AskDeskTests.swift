import GaiaSDK
import XCTest
@testable import Gaia

@MainActor
final class AskDeskTests: XCTestCase {
    private func prepare(
        _ starter: DeskMailStarter, detail: Chat = DeskChatDetail.valid,
        isCurrent: () -> Bool = { true }
    ) async throws -> DeskMailChat {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DeskChatTransport.self]
        let api = GaiaClient(endpoint: URL(string: "https://desk.invalid/api/v1")!,
                             session: URLSession(configuration: config)) { _ in "fixture" }
        let credentials = OAuthCredentialState(read: { _ in nil }, write: { _, _ in true }, remove: { _ in /* The fixture has no persistent credentials. */ })
        let store = AppSessionStore(credentials: credentials)
        do {
            let result = try await DeskMailChat.prepare(
                starter, model: "tool-model", api: api, session: store,
                service: DeskChatDetail(detail), authority: credentials.currentAuthority, isCurrent: isCurrent
            )
            XCTAssertEqual(store.conversations.map(\.id), ["mail-chat"])
            return result
        } catch {
            XCTAssertTrue(store.conversations.isEmpty)
            throw error
        }
    }

    func testEachStarterOpensAnUnsentRegularChat() async throws {
        XCTAssertEqual(DeskMailStarter.allCases.count, 6)
        XCTAssertEqual(Set(DeskMailStarter.allCases.map(\.prompt)).count, 6)
        for starter in DeskMailStarter.allCases {
            let result = try await prepare(starter)
            XCTAssertEqual(result.prompt, starter.prompt)
            XCTAssertEqual(result.chat.fresh, false)
            XCTAssertNil(result.chat.projectId)
            XCTAssertNil(result.chat.assistantId)
        }
    }

    func testRejectsUnverifiedOrOccupiedChatsBeforePublishing() async throws {
        let variants: [[String: Any]] = [
            ["userId": "other"], ["assistantId": "named"], ["fresh": true], ["fresh": NSNull()],
            ["projectId": "private-project"], ["latestMessageSequence": 1], ["id": "other"],
            ["model": "other"]
        ]
        let encoded = try JSONEncoder().encode(DeskChatDetail.valid)
        let valid = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        for change in variants {
            let value = valid.merging(change) { _, replacement in replacement }
            let data = try JSONSerialization.data(withJSONObject: value)
            let changed = try JSONDecoder().decode(Chat.self, from: data)
            do {
                _ = try await prepare(.draft, detail: changed)
                XCTFail("Opened an unexpected chat for \(change.keys)")
            } catch NetworkError.invalidResponse {
                continue
            }
        }
    }

    func testCurrentSessionRequiredBetweenAccountCheckAndCreation() async throws {
        var checks = 0
        do {
            _ = try await prepare(.manage) {
                checks += 1
                return checks == 1
            }
            XCTFail("Opened a chat after the session changed")
        } catch is CancellationError {
            XCTAssertEqual(checks, 2)
        }
    }

    func testMailModelChoiceMatchesChatFunctionSupport() async {
        let toolModel = Model(id: "text", name: "Text", provider: "fixture", supportsTools: true)
        let imageModel = Model(id: "image", name: "Image", provider: "fixture", supportsTools: true,
                               supportsConversationalImageEditing: true)
        XCTAssertEqual(DeskMailTool.supported(by: toolModel), true)
        XCTAssertEqual(DeskMailTool.supported(by: imageModel), false)
        XCTAssertNil(DeskMailTool.supported(by: nil))
        XCTAssertTrue(DeskMailTool.needsSelection(defaultID: "removed", catalog: []))
        XCTAssertTrue(DeskMailTool.needsSelection(defaultID: "removed", catalog: [imageModel]))
        XCTAssertFalse(DeskMailTool.needsSelection(defaultID: "text", catalog: [toolModel]))
        XCTAssertFalse(DeskMailTool.needsSelection(defaultID: "text", catalog: nil))
    }

    func testStarterToolsAreScopedToTheBuiltInCatalog() async {
        func group(_ id: String, _ provider: String, _ name: String) -> ToolInfo {
            ToolInfo(id: id, description: "", provider: provider, functions: [.init(name: name, description: nil)])
        }
        let catalog = DeskMailTool.available(in: [
            group("integrations", "gaia-framework", "prepare_desk_mail"),
            group("insights", "gaia-framework", "schedule_mail_briefing"),
            group("integrations", "other", "find_desk_items"),
            group("other", "gaia-framework", "list_integrations")
        ])
        XCTAssertEqual(catalog, [.prepare, .schedule])
        XCTAssertEqual(DeskMailStarter.draft.tools, [.accounts, .search, .prepare])
        XCTAssertEqual(DeskMailStarter.summarize.tools, [.accounts, .search, .action])
        XCTAssertEqual(DeskMailStarter.organize.tools, [.accounts, .search, .action])
        XCTAssertEqual(DeskMailStarter.track.tools, [.accounts, .search, .track])
        XCTAssertEqual(DeskMailStarter.schedule.tools, [.accounts, .schedule])
        XCTAssertEqual(DeskMailStarter.manage.tools, [.list, .stop])
    }
}

private final class DeskChatDetail: ConversationPolicyServing {
    static let valid = Chat(id: "mail-chat", title: "Mail assistance", model: "tool-model", userId: "owner", fresh: false)
    let chat: Chat

    init(_ chat: Chat) { self.chat = chat }

    func fetchChat(chatId: String) async throws -> Chat {
        XCTAssertEqual(chatId, Self.valid.id)
        return chat
    }

    func updateWorkUpdates(chatId _: String, workUpdates _: WorkUpdates) async throws { XCTFail("Unexpected update") }
    func updateFresh(chatId _: String, fresh _: Bool) async throws { XCTFail("Unexpected update") }
    func updateDelegation(chatId _: String, delegation _: DelegationSettings?) async throws { XCTFail("Unexpected update") }
}

private final class DeskChatTransport: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }

    override func startLoading() {
        guard let url = request.url else { return XCTFail("Missing URL") }
        let output: Data
        switch (request.httpMethod, url.path) {
        case ("GET", "/api/v1/users/me"):
            output = Data(#"{"id":"owner"}"#.utf8)
        case ("POST", "/api/v1/conversations"):
            var data = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 2048)
                let count = stream.read(&bytes, maxLength: bytes.count)
                if count > 0 { data = Data(bytes.prefix(count)) }
            }
            let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            XCTAssertEqual(payload?.count, 3)
            XCTAssertEqual(payload?["fresh"] as? Bool, false)
            XCTAssertEqual(payload?["title"] as? String, "Mail assistance")
            XCTAssertEqual(payload?["model"] as? String, "tool-model")
            output = (try? JSONEncoder().encode(DeskChatDetail.valid)) ?? Data()
        default:
            XCTFail("Unexpected request while preparing unsent chat")
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: output)
        client?.urlProtocolDidFinishLoading(self)
    }
}
