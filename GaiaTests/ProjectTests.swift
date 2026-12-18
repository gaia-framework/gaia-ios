import GaiaSDK
import XCTest
@testable import Gaia

final class ProjectTests: XCTestCase {
    func testDocumentActionsMatchProcessingState() {
        var entry = ProjectEntry(id: "doc", title: "Notes", status: "extracting")
        XCTAssertTrue(entry.isProcessing)
        XCTAssertFalse(entry.canRetry)
        entry = ProjectEntry(id: "doc", title: "Notes", status: "failed", errorCode: "document_invalid_pdf")
        XCTAssertFalse(entry.isProcessing)
        XCTAssertFalse(entry.canRetry)
        XCTAssertNotNil(entry.failureGuidance)
        entry.errorCode = "processing_interrupted"
        XCTAssertTrue(entry.canRetry)
    }

    func testNewChatDistinguishesInheritanceOptOutAndOverride() throws {
        let project = try JSONDecoder().decode(GaiaProject.self, from: Data(#"{"id":"p","name":"Research","revision":4,"pinned":true,"memoryMode":"project-only","defaultAssistantId":"default"}"#.utf8))
        let base = ProjectsService.chatBody(project, model: "m", assistant: nil)
        XCTAssertNil(base["assistantId"])
        XCTAssertEqual(base["projectId"], .string("p"))
        XCTAssertEqual(ProjectsService.chatBody(project, model: "m", assistant: .null)["assistantId"], .null)
        XCTAssertEqual(ProjectsService.chatBody(project, model: "m", assistant: .string("override"))["assistantId"], .string("override"))
    }
}

@MainActor
final class ProjectMarinTests: XCTestCase {
    private var services: ServiceBundle!
    private var projects = [GaiaProject]()
    private var chatIDs = [String]()
    private var assistants = [Assistant]()
    private let label = "Projects QA " + UUID().uuidString.prefix(8)

    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_PROJECTS_LIVE"] == "1")
        let profile = try requireLiveTestServer()
        try XCTSkipUnless(OAuthCredentialState.shared.snapshot().refreshToken != nil, "Sign in to GAIA on this simulator.")
        if OAuthCredentialState.shared.snapshot().accessToken == nil {
            let service = AuthService(
                baseURL: profile.api.absoluteString,
                apiVersion: "",
                apiKey: ""
            )
            _ = try await service.refreshTokenAsync()
        }
        services = try ServiceHelper.setupServices()
    }

    override func tearDown() async throws {
        guard let services else { return }
        for id in chatIDs {
            _ = try await services.integrationService.apiClient.request("/conversations/\(id)", method: .DELETE)
        }
        for project in projects {
            for entry in try await services.projectsService.memories(project) {
                try await services.projectsService.delete(entry, document: false)
            }
            for entry in try await services.projectsService.documents(project) {
                try await services.projectsService.delete(entry, document: true)
            }
            // The list can hide a document while its background deletion still blocks the folder.
            for attempt in 0...30 {
                do {
                    try await services.projectsService.delete(project)
                    break
                } catch NetworkError.apiError(statusCode: 409, message: _, code: _) where attempt < 30 {
                    try await Task.sleep(for: .seconds(1))
                }
            }
        }
        for assistant in assistants { try await services.assistantService.deleteAssistant(id: assistant.id) }
    }

    private func folder(_ suffix: String, mode: String, assistant: String? = nil) async throws -> GaiaProject {
        let project = try await services.projectsService.save(nil, name: label + suffix, instructions: "QA instructions", mode: mode, assistant: assistant)
        projects.append(project)
        return project
    }

    func testProjectLifecycle() async throws {
        let api = services.projectsService
        let model = try await services.modelService.fetchModels().first.map(\.id)
        let modelID = try XCTUnwrap(model)
        for suffix in [" A", " B"] {
            let assistant = try await services.assistantService.createAssistant(params: .init(name: label + suffix, description: "Projects QA", model: modelID, instructions: "Answer briefly.", tools: []))
            assistants.append(assistant)
        }
        let first = try await folder(" A", mode: "default", assistant: assistants[0].id)
        let second = try await folder(" B", mode: "project-only")
        try await api.pin(second)
        let listed = try await api.list().filter { [first.id, second.id].contains($0.id) }
        XCTAssertEqual(listed.map(\.id), [second.id, first.id])
        XCTAssertEqual(listed.first?.pinned, true)
        do {
            _ = try await api.save(second, name: second.name, instructions: "Stale", mode: second.memoryMode, assistant: nil)
            XCTFail("Stale revision accepted")
        } catch let error as NetworkError {
            switch error {
            case .apiError(409, _, _), .httpError(409, _): break
            default: throw error
            }
        }
        let choices: [JSONValue?] = [nil, .null, .string(assistants[1].id)]
        let expected: [String?] = [assistants[0].id, nil, assistants[1].id]
        for (index, choice) in choices.enumerated() {
            let chat = try await api.createChat(first, model: modelID, assistant: choice)
            chatIDs.append(chat.id)
            let saved = try await services.conversationService.fetchChat(chatId: chat.id)
            XCTAssertEqual(saved.assistantId, expected[index])
            let store = AppSessionStore()
            let canonical = try await store.hydrateConversation(chat.id, using: services.conversationService,
                                                               authority: OAuthCredentialState.shared.snapshot().authority)
            let model = ChatViewModel(services: services, id: chat.id)
            model.observeConversationModel(.init(canonical))
            await model.syncAssistantContext(conversationAssistantId: canonical.assistantId)
            XCTAssertEqual(store.conversations.first?.id, chat.id)
            XCTAssertEqual(model.selectedModel, saved.model)
            XCTAssertEqual(model.activeAssistant?.id, expected[index])
        }
        let edited = try await api.save(first, name: first.name, instructions: "Changed instructions", mode: first.memoryMode, assistant: assistants[1].id)
        let next = try await api.createChat(edited, model: modelID, assistant: nil)
        chatIDs.append(next.id)
        let nextRecord = try await services.conversationService.fetchChat(chatId: next.id)
        XCTAssertEqual(nextRecord.assistantId, assistants[1].id)
        let original = try await services.conversationService.fetchChat(chatId: chatIDs[0])
        XCTAssertEqual(original.assistantId, assistants[0].id)

        let personal = try await services.conversationService.createConversation(title: label + " personal", model: modelID)
        chatIDs.append(personal.id)
        let chat = ProjectChat(id: personal.id, title: personal.title, projectId: nil)
        let content: [String: JSONValue] = ["content": .array([.object(["type": .string("text"), "text": .string(label)])])]
        try await services.integrationService.apiClient.requestVoid("/conversations/\(chat.id)/messages", method: .POST, payload: content)
        let transcript = try await services.messageService.fetchMessages(chatId: chat.id)
        XCTAssertEqual(transcript.first?.content.first?.text, label)
        try await api.move(chat, to: second)
        let moved = try await api.chats().first { $0.id == personal.id }
        XCTAssertEqual(moved?.projectId, second.id)
        do { try await api.delete(second); XCTFail("Nonempty project-only folder deleted") }
        catch let error as NetworkError {
            switch error {
            case .apiError(409, _, _), .httpError(409, _): break
            default: throw error
            }
        }
        try await api.move(chat, to: nil)
        let detached = try await api.chats().first { $0.id == personal.id }
        XCTAssertEqual(detached?.id, personal.id)
        XCTAssertNil(detached?.projectId)
        let after = try await services.messageService.fetchMessages(chatId: chat.id)
        XCTAssertEqual(after.map(\.id), transcript.map(\.id))
        XCTAssertEqual(after.first?.content.first?.text, label)
    }

    func testProjectFilesAndMemories() async throws {
        let api = services.projectsService
        let first = try await folder(" Source", mode: "project-only")
        let second = try await folder(" Target", mode: "default")
        try await api.addMemory(label + " uses metric units.", project: first)
        let memories = try await api.memories(first)
        let memory = try XCTUnwrap(memories.first)
        let otherMemories = try await api.memories(second)
        XCTAssertTrue(otherMemories.isEmpty)
        try await api.move(memory, document: false, to: second.id)
        let moved = try await api.memories(second)
        XCTAssertEqual(moved.first?.id, memory.id)
        try await api.delete(memory, document: false)

        let bytes = Data((label + " file round trip.\n").utf8)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(label + ".txt")
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        try await api.upload(file, project: first)
        var ready: ProjectEntry?
        for _ in 0..<40 {
            let entry = try await api.documents(first).first
            if entry?.status == "ready" { ready = entry; break }
            if entry?.status == "failed" { XCTFail("Reference processing failed"); return }
            try await Task.sleep(for: .seconds(2))
        }
        let document = try XCTUnwrap(ready, "Timed out waiting for document processing")
        XCTAssertTrue(document.originalAvailable)
        let exported = try await api.download(document)
        XCTAssertEqual(exported, bytes)
        let otherDocs = try await api.documents(second)
        XCTAssertTrue(otherDocs.isEmpty)
        try await api.move(document, document: true, to: second.id)
        let movedDocs = try await api.documents(second)
        XCTAssertEqual(movedDocs.first?.id, document.id)
        try await api.delete(document, document: true)
    }
}

@MainActor
final class ProjectRegressionTests: ConfiguredServerTestCase {
    override var fixtureHost: String { "projects.invalid" }
    private func credentials() -> OAuthCredentialState {
        OAuthCredentialState(read: { _ in nil }, write: { _, _ in true }, remove: { _ in })
    }

    private func service(credentials: OAuthCredentialState) -> ProjectsService {
        if KeychainHelper.getFromKeychain(key: "BEARER_TOKEN") == nil {
            KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: "offline-project-test")
            addTeardownBlock { KeychainHelper.deleteFromKeychain(key: "BEARER_TOKEN") }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProjectResponseProtocol.self]
        let api = APIClient(session: URLSession(configuration: configuration),
                            configuration: .init(baseURL: "https://projects.invalid/api", apiVersion: "v1", apiKey: ""))
        addTeardownBlock { @MainActor in ProjectResponseProtocol.receive = nil }
        return ProjectsService(apiClient: api, credentials: credentials)
    }

    private var project: GaiaProject {
        GaiaProject(id: "private-project", name: "Research", instructions: nil, revision: 1,
                    pinned: false, memoryMode: "project-only", defaultAssistantId: nil)
    }

    func testPaginationRejectsAccountChangeBeforeReturningOrFetchingMore() async throws {
        for document in [false, true] {
            for hasMore in [false, true] {
                let credentials = credentials()
                let service = service(credentials: credentials)
                var requests = 0
                ProjectResponseProtocol.receive = { response in
                    requests += 1
                    credentials.clear()
                    response.respond(document
                        ? "{\"items\":[{\"id\":\"old\",\"status\":\"ready\",\"originalAvailable\":true}],\"hasMore\":\(hasMore)}"
                        : "{\"memories\":[{\"id\":\"old\",\"content\":\"Private\"}],\"nextCursor\":\(hasMore ? "\"next\"" : "null")}")
                }
                do {
                    _ = try await document ? service.documents(project) : service.memories(project)
                    XCTFail("Previous-account pages must be discarded")
                } catch is CancellationError { }
                XCTAssertEqual(requests, 1, "Do not fetch another page with the new account")
            }
        }
    }

    func testPaginationRetainsBothPagesForTheSameAccount() async throws {
        for document in [false, true] {
            let service = service(credentials: credentials())
            var requests = 0
            ProjectResponseProtocol.receive = { response in
                requests += 1
                let query = URLComponents(url: response.request.url!, resolvingAgainstBaseURL: false)?.queryItems
                if requests == 2 {
                    XCTAssertEqual(query?.first { $0.name == (document ? "offset" : "cursor") }?.value,
                                   document ? "1" : "next")
                }
                response.respond(document
                    ? "{\"items\":[{\"id\":\"item-\(requests)\",\"status\":\"ready\",\"originalAvailable\":true}],\"hasMore\":\(requests == 1)}"
                    : "{\"memories\":[{\"id\":\"item-\(requests)\",\"content\":\"Notes\"}],\"nextCursor\":\(requests == 1 ? "\"next\"" : "null")}")
            }
            let entries = try await document ? service.documents(project) : service.memories(project)
            XCTAssertEqual(entries.map(\.id), ["item-1", "item-2"])
        }
    }

    func testConversationHydrationWorksWithoutSessionEventsAndPreservesNewerSummaries() async throws {
        let credentials = credentials()
        let store = AppSessionStore(credentials: credentials)
        let service = ProjectConversationFixture()
        let authority = credentials.snapshot().authority
        XCTAssertTrue(store.conversations.isEmpty)
        let chat = try await store.hydrateConversation("chat", using: service, authority: authority)
        XCTAssertEqual(chat.model, "project-model")
        XCTAssertEqual(store.conversations.first?.assistantId, "project-assistant")
        service.chat = Chat(id: "chat", title: "Updated", model: "newer-model", summaryVersion: 2, assistantId: "newer-assistant")
        _ = try await store.hydrateConversation("chat", using: service, authority: authority)
        service.chat = chat
        let current = try await store.hydrateConversation("chat", using: service, authority: authority)
        XCTAssertEqual(current.model, "newer-model")
        XCTAssertEqual(current.assistantId, "newer-assistant")
        XCTAssertEqual(store.conversations.count, 1)
    }

    func testMetadataSummariesPreserveInstructionsButAllowExplicitChanges() async throws {
        let credentials = credentials()
        let store = AppSessionStore(credentials: credentials)
        let service = ProjectConversationFixture()
        service.chat = Chat(id: "chat", title: "Project chat", model: "project-model",
                            summaryVersion: 1, instructions: "Saved conversation guidance")
        _ = try await store.hydrateConversation("chat", using: service, authority: credentials.snapshot().authority)

        func apply(version: Int, instructions: String = "") throws {
            let json = """
            {"id":"chat","title":"Updated title","model":"project-model","userId":"user",
             "summaryVersion":\(version),"hasUnread":true\(instructions)}
            """
            let summary = try JSONDecoder().decode(UserConversationSummaryProjection.self, from: Data(json.utf8))
            store.applyConversationSummary(summary)
        }

        try apply(version: 2)
        XCTAssertEqual(store.conversations.first?.instructions, "Saved conversation guidance")
        XCTAssertEqual(store.conversations.first?.title, "Updated title")
        XCTAssertEqual(store.conversations.first?.hasUnread, true)
        try apply(version: 3, instructions: #", "instructions":"Changed guidance""#)
        XCTAssertEqual(store.conversations.first?.instructions, "Changed guidance")
        try apply(version: 4, instructions: #", "instructions":"""#)
        XCTAssertEqual(store.conversations.first?.instructions, "")
        try apply(version: 5, instructions: #", "instructions":null"#)
        XCTAssertNil(store.conversations.first?.instructions)
        try apply(version: 3, instructions: #", "instructions":"Stale guidance""#)
        XCTAssertNil(store.conversations.first?.instructions, "Older summaries must not restore cleared instructions")
        try apply(version: 6)
        XCTAssertNil(store.conversations.first?.instructions)
    }

    func testListRefreshPreservesOmittedInstructionsAndAcceptsExplicitClears() async throws {
        let credentials = credentials()
        let store = AppSessionStore(credentials: credentials)
        let service = ProjectConversationFixture()
        service.chat = Chat(id: "chat", title: "Project chat", model: "project-model",
                            summaryVersion: 1, instructions: "Saved guidance")
        _ = try await store.hydrateConversation("chat", using: service, authority: credentials.snapshot().authority)

        func refresh(version: Int, instructions: String = "") throws {
            let json = """
            [{"id":"chat","title":"Refreshed title","model":"new-model",
              "summaryVersion":\(version)\(instructions)}]
            """
            store.applyConversationList(try JSONDecoder().decode([Chat].self, from: Data(json.utf8)))
        }

        try refresh(version: 2)
        XCTAssertEqual(store.conversations.first?.instructions, "Saved guidance")
        XCTAssertEqual(store.conversations.first?.title, "Refreshed title")
        XCTAssertEqual(store.conversations.first?.model, "new-model")
        try refresh(version: 3, instructions: #", "instructions":"New guidance""#)
        XCTAssertEqual(store.conversations.first?.instructions, "New guidance")
        try refresh(version: 4, instructions: #", "instructions":"""#)
        XCTAssertEqual(store.conversations.first?.instructions, "")
        try refresh(version: 5, instructions: #", "instructions":null"#)
        XCTAssertNil(store.conversations.first?.instructions)
        let roundTrip = try JSONDecoder().decode(Chat.self, from: JSONEncoder().encode(XCTUnwrap(store.conversations.first)))
        XCTAssertTrue(roundTrip.includesInstructions, "An explicit null must survive serialization")
        XCTAssertNil(roundTrip.instructions)
        try refresh(version: 3, instructions: #", "instructions":"Stale guidance""#)
        XCTAssertNil(store.conversations.first?.instructions)
        try refresh(version: 6)
        XCTAssertNil(store.conversations.first?.instructions)
        store.applyConversationList([])
        try refresh(version: 7)
        XCTAssertNil(store.conversations.first?.instructions, "Removed rows must not retain cached instructions")
    }

    func testHydrationRacingNewerSummariesRetainsDetailsWithoutOverwritingNewerInstructions() async throws {
        for hasPreviousInstructions in [false, true] {
            for useList in [false, true] {
                for (field, expected) in [
                    ("", Optional("Saved guidance")),
                    (#", "instructions":"New guidance""#, Optional("New guidance")),
                    (#", "instructions":"""#, Optional("")),
                    (#", "instructions":null"#, nil)
                ] {
                    let credentials = credentials()
                    let store = AppSessionStore(credentials: credentials)
                    let service = ProjectConversationFixture()
                    if hasPreviousInstructions {
                        service.chat = Chat(id: "chat", title: "Initial", model: "initial-model",
                                            summaryVersion: 0, instructions: "Earlier guidance")
                        _ = try await store.hydrateConversation("chat", using: service, authority: credentials.snapshot().authority)
                    }
                    service.chat = Chat(id: "chat", title: "Old title", model: "old-model",
                                        summaryVersion: 1, instructions: "Saved guidance")
                    let json = """
                    {"id":"chat","title":"New title","model":"new-model","userId":"user",
                     "summaryVersion":2,"hasUnread":true\(field)}
                    """
                    let summary = try JSONDecoder().decode(UserConversationSummaryProjection.self, from: Data(json.utf8))
                    let listItem = try JSONDecoder().decode(Chat.self, from: Data(json.utf8))
                    service.beforeResponse = {
                        if useList { store.applyConversationList([listItem]) }
                        else { store.applyConversationSummary(summary) }
                    }
                    let chat = try await store.hydrateConversation("chat", using: service, authority: credentials.snapshot().authority)
                    XCTAssertEqual(chat.instructions, expected, "List: \(useList), field: \(field)")
                    XCTAssertTrue(chat.includesInstructions)
                    XCTAssertEqual(chat.title, "New title")
                    XCTAssertEqual(chat.model, "new-model")
                    XCTAssertEqual(chat.summaryVersion, 2)
                    XCTAssertEqual(chat.hasUnread, true)
                }
            }
        }
    }

    func testConversationHydrationCannotRestoreClearedSession() async throws {
        let credentials = credentials()
        let store = AppSessionStore(credentials: credentials)
        let service = ProjectConversationFixture()
        let authority = credentials.snapshot().authority
        service.beforeResponse = { store.clear() }
        do {
            _ = try await store.hydrateConversation("chat", using: service, authority: authority)
            XCTFail("A cleared session must reject in-flight detail even if credentials have not changed yet")
        } catch is CancellationError { }
        XCTAssertTrue(store.conversations.isEmpty)
    }

    func testDeletedConversationCannotBeRestoredByLateDetailOrSummaries() async throws {
        let credentials = credentials()
        let store = AppSessionStore(credentials: credentials)
        let service = ProjectConversationFixture()
        service.beforeResponse = { store.removeConversation("chat") }
        do {
            _ = try await store.hydrateConversation("chat", using: service, authority: credentials.snapshot().authority)
            XCTFail("A detail response must not restore a deleted conversation")
        } catch is CancellationError { }
        XCTAssertTrue(store.conversations.isEmpty)
        store.applyConversationList([service.chat])
        XCTAssertTrue(store.conversations.isEmpty, "An older list must not restore the deleted row")
        let json = #"{"id":"chat","title":"Stale","model":"model","userId":"user","summaryVersion":2}"#
        store.applyConversationSummary(try JSONDecoder().decode(UserConversationSummaryProjection.self, from: Data(json.utf8)))
        XCTAssertTrue(store.conversations.isEmpty, "A late summary must not restore the deleted row")
        store.applyConversationList([Chat(id: "other", title: "Other chat", model: "model")])
        XCTAssertEqual(store.conversations.map(\.id), ["other"])
        store.clear()
        service.beforeResponse = nil
        let fresh = try await store.hydrateConversation("chat", using: service, authority: credentials.snapshot().authority)
        XCTAssertEqual(fresh.id, "chat", "Deletion tracking belongs to the previous session")
    }

    func testConversationPresentationRejectsChangesAfterHydration() async throws {
        for change in ["delete", "reset", "account", "unrelated"] {
            let credentials = credentials()
            let store = AppSessionStore(credentials: credentials)
            let authority = credentials.snapshot().authority
            let context = try store.beginConversationLoad("chat", authority: authority)
            _ = try await store.hydrateConversation("chat", using: ProjectConversationFixture(), authority: authority)
            XCTAssertNoThrow(try store.validateConversationLoad(context))

            // Assistant loading can suspend after hydration, before the destination presents.
            switch change {
            case "delete": store.removeConversation("chat")
            case "reset": store.clear()
            case "account": credentials.clear()
            default: store.removeConversation("other")
            }

            if change == "unrelated" {
                XCTAssertNoThrow(try store.validateConversationLoad(context))
            } else {
                XCTAssertThrowsError(try store.validateConversationLoad(context)) { error in
                    XCTAssertTrue(error is CancellationError, "Reject presentation after \(change)")
                }
            }
        }
    }

    func testConversationHydrationRejectsLatePreviousAccountResponse() async throws {
        let credentials = credentials()
        let store = AppSessionStore(credentials: credentials)
        let service = ProjectConversationFixture()
        service.beforeResponse = { credentials.clear() }
        do {
            _ = try await store.hydrateConversation("chat", using: service, authority: credentials.snapshot().authority)
            XCTFail("Previous-account conversation must be discarded")
        } catch is CancellationError { }
        XCTAssertTrue(store.conversations.isEmpty)
    }

    func testConversationHydrationPropagatesFailureAndCanRetry() async throws {
        let credentials = credentials()
        let store = AppSessionStore(credentials: credentials)
        let service = ProjectConversationFixture()
        service.failure = URLError(.notConnectedToInternet)
        do {
            _ = try await store.hydrateConversation("chat", using: service, authority: credentials.snapshot().authority)
            XCTFail("Opening must wait for a canonical conversation")
        } catch let error as URLError { XCTAssertEqual(error.code, .notConnectedToInternet) }
        XCTAssertTrue(store.conversations.isEmpty)
        service.failure = nil
        _ = try await store.hydrateConversation("chat", using: service, authority: credentials.snapshot().authority)
        XCTAssertEqual(store.conversations.first?.id, "chat")
    }
}

private final class ProjectResponseProtocol: URLProtocol {
    @MainActor static var receive: ((ProjectResponseProtocol) -> Void)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Task { @MainActor in Self.receive?(self) } }
    override func stopLoading() { }

    func respond(_ json: String) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200,
                                                           httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class ProjectConversationFixture: ConversationPolicyServing {
    var chat = Chat(id: "chat", title: "Project chat", model: "project-model", summaryVersion: 1, assistantId: "project-assistant")
    var beforeResponse: (() -> Void)?
    var failure: Error?
    func fetchChat(chatId: String) async throws -> Chat {
        beforeResponse?()
        if let failure { throw failure }
        return chat
    }
    func updateWorkUpdates(chatId: String, workUpdates: WorkUpdates) async throws {}
    func updateFresh(chatId: String, fresh: Bool) async throws {}
    func updateDelegation(chatId: String, delegation: DelegationSettings?) async throws { }
}
