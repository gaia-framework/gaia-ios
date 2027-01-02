import GaiaSDK
import XCTest
@testable import Gaia

final class ChatCodeTests: XCTestCase {
    func testInitialChatTitleEndsAtAWordBoundary() {
        XCTAssertEqual(ChatViewModel.initialTitle("Use GAIA Code in Calendar Kiosk"), "Use GAIA Code in…")
        XCTAssertEqual(ChatViewModel.initialTitle("Use GAIA Code today please"), "Use GAIA Code today…")
        XCTAssertEqual(ChatViewModel.initialTitle("Short message"), "Short message")
        XCTAssertEqual(ChatViewModel.initialTitle(String(repeating: "📆", count: 21)), String(repeating: "📆", count: 19) + "…")
    }

    private let sharedTools: Set<String> = ["list_code_targets", "list_code_tasks",
                                            "get_code_task_status", "get_code_task_results"]
    private let confirmTools: Set<String> = ["start_code_task", "continue_code_task", "stop_code_task"]
    private let automaticTools: Set<String> = ["start_code_task_automatic", "continue_code_task_automatic",
                                               "stop_code_task_automatic"]

    func testOnlyCompletedAssistantDraftFromCurrentTurnCanBeReviewed() {
        let id = String(repeating: "a", count: 64)
        func message(tool: String = "gaiaCodeDelegation", status: String = "completed", text: String = "Fix filter") -> ChatMessage {
            let item = MessageContentItem(type: "tool_invocation", text: nil, url: nil, toolId: tool,
                functionName: "prepare_code_task", status: status, displayResult: .object(["value": .object([
                    "id": .string(id), "status": .string("draft"), "task": .string(text),
                    "targetId": .string("untrusted"), "model": .string("untrusted")
                ])]))
            return ChatMessage(message: "", isUser: false, content: [item])
        }
        let proposal = message()
        let user = ChatMessage(message: "prepare_code_task", isUser: true)
        let draft = ChatCodeTask.latest(in: [user, proposal], origin: "chat")
        XCTAssertEqual(draft?.binding, CodeChatBinding(origin: "chat", draftID: id))
        XCTAssertEqual(draft?.text, "Fix filter")
        XCTAssertNil(ChatCodeTask.latest(in: [proposal, user], origin: "chat"))
        XCTAssertNil(ChatCodeTask.latest(in: [proposal], origin: nil))
        var wrongRole = proposal
        wrongRole.isAssistantRole = false
        for invalid in [wrongRole, message(tool: "foreign"), message(status: "running"),
                        message(text: " "), message(text: String(repeating: "😀", count: 751))] {
            XCTAssertNil(ChatCodeTask.latest(in: [invalid], origin: "chat"))
        }
    }

    @MainActor
    func testToolOptInsAreIndependentAndRevokedWithAccountOrPolicy() throws {
        let authority = UUID()
        var choice = ChatCodeTools()
        choice.reconcile(try catalog(), authority: authority)
        XCTAssertTrue(choice.enabled(for: authority).isEmpty)
        choice.suggestions = true
        XCTAssertEqual(choice.enabled(for: authority), ["prepare_code_task"])
        choice.tasks = true
        let common = sharedTools.union(["prepare_code_task"])
        XCTAssertEqual(Set(choice.enabled(for: authority)), common.union(confirmTools))
        XCTAssertTrue(choice.enabled(for: UUID()).isEmpty)
        choice.reconcile(try catalog(policy: "automatic"), authority: authority)
        XCTAssertFalse(choice.tasks)
        XCTAssertEqual(choice.enabled(for: authority), ["prepare_code_task"])
        choice.tasks = true
        XCTAssertEqual(Set(choice.enabled(for: authority)), common.union(automaticTools))
        choice.reconcile(try catalog(), authority: authority)
        XCTAssertFalse(choice.tasks)
        XCTAssertEqual(choice.enabled(for: authority), ["prepare_code_task"])
        choice.reconcile(try catalog(tasks: false), authority: authority)
        choice.tasks = true
        XCTAssertEqual(choice.enabled(for: authority), ["prepare_code_task"])
        choice.reconcile(try catalog(policy: "unknown"), authority: authority)
        choice.tasks = true
        XCTAssertEqual(choice.enabled(for: authority), ["prepare_code_task"])
        choice.reconcile(nil, authority: authority)
        XCTAssertTrue(choice.enabled(for: authority).isEmpty)
    }

    @MainActor
    func testSendRechecksConversationAndDoesNotInheritOrdinaryToolPreferences() async throws {
        let suite = "chat-code-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsManager(defaults: defaults)
        let reserved = sharedTools.union(confirmTools).union(automaticTools).union(["prepare_code_task"])
        XCTAssertEqual(ChatCodeTools.names, reserved)
        let all = reserved.union(["gaiaCodeChat", "gaiaCodeDelegation"])
        settings.enabledTools = Dictionary(uniqueKeysWithValues: all.map { ($0, true) })
        XCTAssertTrue(settings.selectedToolNames.isEmpty)
        let model = Model(id: "chat", name: "Chat", provider: "test", supportsTools: true)
        let personal = Chat(id: "chat", title: "Personal", model: model.id)
        let project = Chat(id: "chat", title: "Project", model: model.id, projectId: "project")
        let fresh = Chat(id: "chat", title: "Fresh", model: model.id, fresh: true)
        let custom = Chat(id: "chat", title: "Assistant", model: model.id, assistantId: "agent")
        for (policy, actions) in [("confirm", confirmTools), ("automatic", automaticTools)] {
            for summary in [personal, project, fresh, custom] {
                let runs = ToolStatusRunStub()
                let chat = ChatViewModel(runsService: runs, id: personal.id, chatModels: [model])
                XCTAssertFalse(chat.allowsChatCode)
                chat.observeConversationModel(.init(personal))
                chat.codeTools.reconcile(try catalog(policy: policy), authority: OAuthCredentialState.shared.currentAuthority)
                chat.codeTools.tasks = true
                chat.sendMessage(draftText: "Check progress", instructions: nil, settings: settings)
                chat.observeConversationModel(.init(summary))
                for _ in 0..<100 where chat.isStartingRun { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertEqual(runs.newRuns, 1)
                XCTAssertEqual(Set(runs.lastTools), summary.projectId == nil && summary.assistantId == nil
                    ? sharedTools.union(actions) : [])
            }
        }
    }

    private func firstChatAPI() throws -> GaiaClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FirstCodeChat.self]
        return GaiaClient(endpoint: try XCTUnwrap(FirstCodeChat.endpoint),
                          session: URLSession(configuration: config)) { _ in "fixture" }
    }

    @MainActor
    func testPolicyChangeDuringFirstSendCannotTransferPermission() async throws {
        let suite = "chat-code-transition-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsManager(defaults: defaults)
        let api = try firstChatAPI()
        let authority = OAuthCredentialState.shared.currentAuthority
        for (before, after) in [("confirm", "automatic"), ("automatic", "confirm")] {
            let runs = ToolStatusRunStub()
            let chat = ChatViewModel(runsService: runs, id: nil, conversations: api.conversations)
            chat.codeTools.reconcile(try catalog(policy: before), authority: authority)
            chat.codeTools.tasks = true
            chat.sendMessage(draftText: "Check progress", instructions: nil, settings: settings)
            chat.codeTools.reconcile(try catalog(policy: after), authority: authority)
            chat.codeTools.tasks = true
            for _ in 0..<100 where chat.isStartingRun { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(runs.newRuns, 1)
            XCTAssertEqual(Set(runs.lastTools), sharedTools)
        }
    }

    @MainActor
    func testFirstMessageCanOptInBeforeTheConversationExists() async throws {
        let suite = "chat-code-first-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsManager(defaults: defaults)
        let api = try firstChatAPI()
        let runs = ToolStatusRunStub()
        let chat = ChatViewModel(runsService: runs, id: nil, conversations: api.conversations)
        XCTAssertTrue(chat.allowsChatCode)
        chat.codeTools.reconcile(try catalog(), authority: OAuthCredentialState.shared.currentAuthority)
        chat.codeTools.suggestions = true
        chat.sendMessage(draftText: "Draft a calendar fix", instructions: nil, settings: settings)
        for _ in 0..<100 where chat.isStartingRun { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(chat.currentChatId, "new-chat")
        XCTAssertEqual(runs.lastTools, ["prepare_code_task"])
    }

    private func catalog(tasks: Bool = true, policy: String = "confirm") throws -> CodeCapabilities {
        try JSONDecoder().decode(CodeCapabilities.self, from: Data("""
        {"enabled":true,"version":1,"canCreate":true,"canReview":true,"targets":[],
         "chatDelegation":true,"chatTasks":\(tasks),"chatTaskPolicy":"\(policy)"}
        """.utf8))
    }
}

private final class FirstCodeChat: URLProtocol {
    static let endpoint: URL? = {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "chat-\(UUID().uuidString.lowercased()).invalid"
        return components.url?.appending(path: "api/v1")
    }()

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* Synchronous fixture. */ }
    override func startLoading() {
        guard let url = request.url, url == Self.endpoint?.appending(component: "conversations"),
              request.httpMethod == "POST",
              let response = HTTPURLResponse(url: url, statusCode: 201, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"id":"new-chat","model":"chat","title":"Calendar"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class CodeSessionFilterTests: XCTestCase {
    private func session(_ state: String, pending: Bool = false, version: Int = 1) throws -> CodeSession {
        var fields: [String: Any] = [
            "id": state, "state": state, "title": "Fix the calendar", "repository": "Agenda",
            "branch": "develop", "model": "Test", "host": "Desktop", "version": version,
            "updatedAt": "2026-01-01T12:00:00Z"
        ]
        if pending {
            fields["approval"] = [
                "id": "step", "summary": "Read a file", "createdAt": "2026-01-01T12:00:00Z", "tools": []
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: fields)
        return try JSONDecoder().decode(CodeSession.self, from: data)
    }

    func testStatusAndSearchPreserveServerOrder() throws {
        let items = try ["queued", "review", "running", "stopped"].map { try session($0) }
        let results = CodeSessionResults(sessions: items, search: "  ", archive: nil)
        XCTAssertEqual(results.rows(for: .all).map(\.id), items.map(\.id))
        for term in ["calendar", "AGENDA ", " develop", "desktop", "test"] {
            let matches = CodeSessionResults(sessions: items, search: term, archive: nil)
            XCTAssertEqual(matches.rows(for: .active).map(\.id), ["queued", "running"])
        }
        let missing = CodeSessionResults(sessions: items, search: "missing", archive: nil)
        XCTAssertTrue(CodeSessionFilter.allCases.allSatisfy { missing.count($0) == 0 && missing.rows(for: $0).isEmpty })
        XCTAssertEqual(results.rows(for: .review).map(\.id), ["review"])
    }

    func testAttentionIncludesWaitingDecisionsAndFailuresButNotStoppedTasks() throws {
        let items = try [session("running", pending: true), session("queued"), session("blocked"),
                         session("stopping", pending: true), session("failed"), session("stopped", pending: true)]
        let results = CodeSessionResults(sessions: items, search: "", archive: nil)
        XCTAssertEqual(results.rows(for: .attention).map(\.id), ["running", "blocked", "failed"])
        XCTAssertEqual(results.count(.attention), 3)
        XCTAssertEqual(results.count(.active), 3)
    }

    func testNewestMatchingFailureHonorsProjectAcknowledgmentWithoutArchiveSupport() throws {
        let state = try JSONDecoder().decode(CodeProjects.self, from: Data("""
        {"version":7,"projects":[{"id":"project","name":"Schedule","pinned":true}],
         "items":[{"sessionId":"failed","projectId":"project","pinned":true,"acknowledgedFailureId":"one"}]}
        """.utf8))
        let task = try JSONDecoder().decode(CodeSession.self, from: Data("""
        {"id":"failed","state":"failed","version":2,"updatedAt":"now","model":"fixture","title":"Fix",
         "branch":"main","host":"QA","repository":"Calendar","attentionReason":"failure",
         "failure":{"id":"one","phase":"execution","outcome":"unknown","retryCheck":false}}
        """.utf8))
        let results = try CodeSessionResults(sessions: [session("failed"), task], search: "schedule",
                                             archive: nil, organization: state)
        XCTAssertEqual(results.rows(for: .all).map(\.version), [2])
        XCTAssertEqual(results.count(.all), 1)
        XCTAssertEqual(results.count(.attention), 0)
        XCTAssertTrue(results.rows(for: .attention).isEmpty)
    }

    func testArchiveAffectsAllCountsButRemainsSearchableAndRestorable() throws {
        let archive = try JSONDecoder().decode(CodeProjects.self, from: Data("""
        {"version":2,"projects":[{"id":"p","name":"App","pinned":true}],"items":[
          {"sessionId":"blocked","pinned":true,"projectId":"p","archivedVersion":1},
          {"sessionId":"review","pinned":false,"archivedVersion":1},
          {"sessionId":"running","pinned":true,"projectId":"p","archivedVersion":1}
        ]}
        """.utf8))
        let items = try [session("blocked"), session("running"), session("review")]
        let results = CodeSessionResults(sessions: items, search: "agenda", archive: archive)
        XCTAssertEqual(results.rows(for: .all).map(\.id), items.map(\.id))
        XCTAssertEqual(results.count(.all), 1)
        XCTAssertEqual(results.count(.active), 1)
        XCTAssertEqual(results.rows(for: .active).map(\.id), ["running"])
        for filter in [CodeSessionFilter.attention, .review] {
            XCTAssertEqual(results.count(filter), 0)
            XCTAssertTrue(results.rows(for: filter).isEmpty)
        }

        let updated = try [session("blocked", version: 2), session("running"), session("review", version: 2)]
        for restored in [CodeSessionResults(sessions: items, search: "", archive: nil),
                         CodeSessionResults(sessions: updated, search: "", archive: archive)] {
            XCTAssertEqual(restored.count(.all), 3)
            for filter in [CodeSessionFilter.active, .attention, .review] {
                XCTAssertEqual(restored.count(filter), 1)
                XCTAssertEqual(restored.rows(for: filter).count, restored.count(filter))
            }
        }
    }

    func testSearchingOlderPagesCountsEachCurrentSessionOnce() throws {
        let page = try JSONDecoder().decode(CodeSessionsClient.Page.self, from: Data("""
        {"sessions":[
          {"id":"blocked","state":"review","title":"Check midnight","repository":"Agenda",
           "branch":"main","model":"Test","host":"Desktop","version":2,"updatedAt":"2026-01-02T12:00:00Z"},
          {"id":"failed","state":"failed","title":"Test midnight","repository":"Agenda",
           "branch":"main","model":"Test","host":"Desktop","version":1,"updatedAt":"2026-01-01T12:00:00Z"}
        ]}
        """.utf8))
        let items = try page.appending(to: [session("blocked"), session("running")])
        let results = CodeSessionResults(sessions: items, search: " MIDNIGHT ", archive: nil)
        XCTAssertEqual(results.count(.all), 2)
        XCTAssertEqual(results.count(.active), 0)
        XCTAssertEqual(results.count(.attention), 1)
        XCTAssertEqual(results.count(.review), 1)
        XCTAssertEqual(results.rows(for: .attention).map(\.id), ["failed"])
        XCTAssertEqual(results.rows(for: .review).map(\.id), ["blocked"])
    }
}
