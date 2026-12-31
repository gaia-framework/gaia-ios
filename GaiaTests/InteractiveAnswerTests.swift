import GaiaSDK
import XCTest
@testable import Gaia

final class InteractiveAnswerTests: XCTestCase {
    typealias Node = InteractiveAnswer.Node

    private func node(_ id: String, _ kind: String = "text", _ value: String = "", parent: String = "",
                      items: [String] = [], label: String = "Test") -> JSONValue {
        .object(["id": .string(id), "parent": .string(parent), "kind": .string(kind), "label": .string(label),
                 "value": .string(value), "items": .array(items.enumerated().map { index, label in
                    .object(["label": .string(label), "detail": .string(""), "value": .string(String(index + 5))])
                 })])
    }

    private func result(_ nodes: [JSONValue], revises: Bool = false) -> JSONValue {
        var value: [String: JSONValue] = ["version": .number(2), "title": .string("Trip"), "nodes": .array(nodes)]
        if revises { value["revises"] = .string("previous") }
        return .object(["value": .object(value)])
    }

    private func call(_ id: String, _ nodes: [JSONValue], revises: Bool = false) -> MessageContentItem {
        MessageContentItem(type: "tool_invocation", text: nil, url: nil, toolInvocationId: id,
                           toolId: "interactiveAnswers", functionName: "present_ui", status: "completed",
                           displayResult: result(nodes, revises: revises))
    }

    private func message(_ content: [MessageContentItem], id: String = "first") -> ChatMessage {
        ChatMessage(id: id, message: "", isUser: false, content: content, backendMessageId: id)
    }

    func testDiscoveryAndSelectionAreExplicitAndScoped() throws {
        let suite = "answer-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsManager(defaults: defaults)
        let function = ToolFunction(name: "present_ui", description: nil)
        let tool = ToolInfo(id: "interactiveAnswers", description: "", provider: "gaia-framework", functions: [function])
        XCTAssertTrue(SettingsManager.offersAnswers([tool]))
        XCTAssertFalse(SettingsManager.offersAnswers([ToolInfo(id: tool.id, description: "", provider: "other", functions: [function])]))
        XCTAssertTrue(SettingsManager.ordinaryTools([tool]).isEmpty)
        settings.enabledTools = [" present_ui ": true, "interactiveAnswers": true, "search": true]
        XCTAssertEqual(settings.selectedToolNames, ["search"])
        XCTAssertEqual(settings.answerMode(for: "a"), .off)
        settings.setAnswerMode(.onRequest, for: "a")
        XCTAssertEqual(SettingsManager(defaults: defaults).answerMode(for: "a"), .onRequest)
        XCTAssertEqual(settings.answerMode(for: "b"), .off)
        XCTAssertEqual(settings.answerMode(for: nil), .off)
    }

    func testSliderTickLimits() {
        XCTAssertNil(InteractiveAnswer.SliderConfig("1|0|10|11"))
        XCTAssertNil(InteractiveAnswer.SliderConfig("1|0|1000001|1"))
        XCTAssertNotNil(InteractiveAnswer.SliderConfig("1|0|10|10"))
        XCTAssertNotNil(InteractiveAnswer.SliderConfig("1|0|1000000|1"))
    }

    @MainActor
    func testPerReplyGateAndPreReceiptFailure() async throws {
        let suite = "answer-send-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsManager(defaults: defaults)
        settings.enabledTools = ["present_ui": true, "interactiveAnswers": true]
        let cases: [(SettingsManager.AnswerMode, String?, Bool, Bool, Bool)] = [
            (.off,"owner",true,false,false), (.onRequest,nil,true,false,false),
            (.onRequest,"someone-else",true,false,false), (.automatic,nil,true,false,true),
            (.automatic,nil,false,false,false), (.automatic,nil,true,true,false), (.onRequest,"owner",true,false,true)
        ]
        for (mode, request, functionCalling, imageModel, allowed) in cases {
            let runs = ToolStatusRunStub()
            let model = Model(id: "chat", name: "Chat", provider: "test", supportsTools: functionCalling,
                              supportsConversationalImageEditing: imageModel)
            let vm = ChatViewModel(runsService: runs, id: "chat", chatModels: [model])
            vm.observeConversationModel(.init(.init(id: "chat", title: "Chat", model: model.id)))
            settings.setAnswerMode(mode, for: "owner")
            var consumed = false
            vm.sendMessage(draftText: "Plan", instructions: nil, settings: settings, answerScope: { "owner" },
                           requestedAccount: request, onConsumeDraft: { consumed = true })
            for _ in 0..<100 where vm.isStartingRun { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(runs.newRuns, 1)
            XCTAssertEqual(runs.lastTools, allowed ? ["present_ui"] : [])
            if allowed && mode == .onRequest { XCTAssertFalse(consumed) }
        }
    }

    @MainActor
    func testPersonalChatMustBeConfirmedAtSendAndAtDispatch() async throws {
        let suite = "answer-context-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsManager(defaults: defaults)
        settings.setAnswerMode(.automatic, for: "owner")
        let model = Model(id: "tools", name: "Chat", provider: "test", supportsTools: true)
        let personal = Chat(id: "chat", title: "Personal", model: model.id)
        let assistant = Chat(id: "chat", title: "Assistant", model: model.id, assistantId: "agent")
        for initial in [nil, assistant, personal] {
            let runs = ToolStatusRunStub()
            let vm = ChatViewModel(runsService: runs, id: "chat", chatModels: [model])
            vm.selectedModel = model.id
            if let initial { vm.observeConversationModel(.init(initial)) }
            XCTAssertEqual(vm.supportsInteractiveAnswers, initial != nil && initial?.assistantId == nil)
            vm.sendMessage(draftText: "Plan", instructions: nil, settings: settings, answerScope: { "owner" })
            // The send task has not run yet. A fresh server summary can supersede a personal one.
            if initial?.assistantId == nil && initial != nil { vm.observeConversationModel(.init(assistant)) }
            for _ in 0..<100 where vm.isStartingRun { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(runs.newRuns, 1)
            XCTAssertTrue(runs.lastTools.isEmpty)
            XCTAssertFalse(vm.insertAnswerDraft("Follow up", in: "chat"))
        }

        let draft = ChatViewModel(runsService: ToolStatusRunStub(), id: nil, chatModels: [model])
        draft.selectedModel = model.id
        XCTAssertTrue(draft.supportsInteractiveAnswers)
        await draft.syncAssistantContext(conversationAssistantId: "unresolved")
        XCTAssertFalse(draft.supportsInteractiveAnswers)
    }

    @MainActor
    func testReusedInvocationKeepsEachMessagesStateAndConsumesOnlyOneReceipt() async throws {
        let suite = "answer-receipt-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsManager(defaults: defaults)
        settings.setAnswerMode(.onRequest, for: "owner")
        let runs = ToolStatusRunStub()
        let model = Model(id: "tools", name: "Chat", provider: "test", supportsTools: true)
        let vm = ChatViewModel(runsService: runs, id: "chat", chatModels: [model])
        vm.observeConversationModel(.init(.init(id: "chat", title: "Personal", model: model.id)))
        var earlier = message([call("shared", [node("a", "checkbox")])], id: "first")
        earlier.runId = "old"
        vm.messages = [earlier]
        let incoming = call("shared", [node("b", "checkbox")], revises: true)
        let streamed = RunContentItem(type: incoming.type, toolInvocationId: incoming.toolInvocationId,
            toolId: incoming.toolId, functionName: incoming.functionName, status: incoming.status,
            displayResult: incoming.displayResult)
        let final = RunContentItem(type: "text", text: "Ready", contentItemId: "summary")
        var consumed = 0
        runs.onSend = { handlers in
            let receipt = CreateRunResponse(runId: "new", conversationId: "chat", triggerMessageId: "user", status: .running)
            XCTAssertEqual(consumed, 0)
            await handlers.onRunCreated?(receipt)
            await handlers.onRunCreated?(receipt)
            XCTAssertEqual(consumed, 1)
            await handlers.onToolInvocationUpdated?(streamed)
            await handlers.onMessageCompleted?("second", [streamed])
            await handlers.onToolInvocationUpdated?(streamed) // Replayed before a text-only continuation.
            await handlers.onMessageCompleted?("third", [final])
            return .init(runId: "new", conversationId: "chat", resultMessageId: "third", content: [streamed, final],
                         text: "Ready", intermediateMessages: [], reasoningText: "", finalStatus: .completed,
                         result: nil, terminalPayload: nil, pendingApproval: nil)
        }
        vm.sendMessage(draftText: "Revise", instructions: nil, settings: settings, answerScope: { "owner" },
                       requestedAccount: "owner", onConsumeDraft: { consumed += 1 })
        for _ in 0..<100 where vm.isStartingRun || vm.activeRunId != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(consumed, 1)
        XCTAssertEqual(runs.lastTools, ["present_ui"])
        var later = message([incoming], id: "second")
        later.runId = "new"
        for transcript in [vm.messages, vm.mergedMessagesPreservingLiveState([earlier, later])] {
            let owners = transcript.filter { !$0.toolInvocationItems.isEmpty }
            XCTAssertEqual(owners.map(\.backendMessageId), ["first", "second"])
            XCTAssertEqual(owners.flatMap(\.toolInvocationItems), earlier.toolInvocationItems + [incoming])
            XCTAssertEqual(owners.compactMap { MessageAnswers($0).entries["shared"]?.parts.first?.message },
                           ["first", "second"])
        }
        runs.onSend = nil
        vm.sendMessage(draftText: "Next", instructions: nil, settings: settings, answerScope: { "owner" })
        for _ in 0..<100 where vm.isStartingRun { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(runs.newRuns, 2)
        XCTAssertTrue(runs.lastTools.isEmpty)
    }

    @MainActor
    func testAnswerStreamedBetweenSavedMessagesBindsOnlyToItsConfirmedOwner() async throws {
        let suite = "answer-stream-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsManager(defaults: defaults)
        let intro = RunContentItem(type: "text", text: "Plan", contentItemId: "intro")
        let previous = RunContentItem(type: "tool_invocation", toolInvocationId: "shared", toolId: "interactiveAnswers",
            functionName: "present_ui", status: "completed", displayResult: result([node("before", "checkbox")]))
        let answer = RunContentItem(type: "tool_invocation", toolInvocationId: "shared", toolId: "interactiveAnswers",
            functionName: "present_ui", status: "completed", displayResult: result([node("after", "checkbox")]))
        // A run can also finish without a second message.completed event. The result can
        // identify a new message or confirm that the update belongs to the first one.
        let cases: [(reuseID: Bool, secondEvent: Bool, resultID: String)] = [
            (false, true, "second"), (true, true, "second"), (false, false, "second"), (false, false, "first")
        ]
        for scenario in cases {
            let runs = ToolStatusRunStub()
            let vm = ChatViewModel(runsService: runs, id: "chat")
            runs.onSend = { [weak vm] handlers in
                await handlers.onRunCreated?(.init(runId: "run", conversationId: "chat", triggerMessageId: "user", status: .running))
                await handlers.onMessageCompleted?("first", scenario.reuseID ? [intro, previous] : [intro])
                await handlers.onToolInvocationUpdated?(answer)
                let provisional = try XCTUnwrap(vm?.messages.last)
                XCTAssertNil(provisional.backendMessageId)
                XCTAssertEqual(provisional.toolInvocationItems, [MessageContentItem(runContentItem: answer)])
                if scenario.secondEvent { await handlers.onMessageCompleted?("second", [answer]) }
                return .init(runId: "run", conversationId: "chat", resultMessageId: scenario.resultID, content: [intro, answer],
                             text: "Plan", intermediateMessages: [], reasoningText: "", finalStatus: .completed,
                             result: nil, terminalPayload: nil, pendingApproval: nil)
            }
            vm.sendMessage(draftText: "Plan", instructions: nil, settings: settings)
            for _ in 0..<100 where vm.isStartingRun || vm.activeRunId != nil { try await Task.sleep(for: .milliseconds(10)) }
            let owners = vm.messages.filter { !$0.toolInvocationItems.isEmpty }
            let expected = scenario.reuseID ? ["first", "second"] : [scenario.resultID]
            XCTAssertEqual(owners.compactMap(\.backendMessageId), expected)
            XCTAssertEqual(owners.compactMap { MessageAnswers($0).entries["shared"]?.parts.first?.message }, expected)
            XCTAssertEqual(owners.flatMap(\.toolInvocationItems), (scenario.reuseID ? [previous, answer] : [answer])
                .map(MessageContentItem.init(runContentItem:)))
            XCTAssertFalse(vm.messages.contains(where: \.isPending))
        }
    }

    #if targetEnvironment(simulator)
    /// Optional live test against a disposable loopback relay. The app owns the
    /// send gate. The adapter uses the native SDK to create and poll the real run.
    @MainActor
    func testOnRequestLivePlanner() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["GAIA_ANSWER_SEND_PORT"].flatMap(UInt16.init),
              let modelID = env["GAIA_ANSWER_MODEL"],
              let endpoint = URL(string: "http://127.0.0.1:\(port)/api/v1") else {
            throw XCTSkip("Requires an isolated test account and a loopback answer relay.")
        }
        let session = URLSession(configuration: .ephemeral, delegate: RefuseRedirects(), delegateQueue: nil)
        let client = GaiaClient(endpoint: endpoint, session: session) { _ in "simulator-fixture" }
        let tools = try await client.tools.listTools()
        let models = try await client.models.list()
        guard SettingsManager.offersAnswers(tools), models.contains(where: { $0.id == modelID && $0.supportsTools == true }) else {
            return XCTFail("Preview or tool support unavailable")
        }
        let conversation = try await client.conversations.createConversation(title: "Apple planner QA", model: modelID)
        let suite = "planner-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsManager(defaults: defaults)
        settings.setAnswerMode(.onRequest, for: suite)
        let runs = ToolStatusRunStub()
        let vm = ChatViewModel(runsService: runs, id: conversation.id, chatModels: models)
        vm.observeConversationModel(.init(conversation))
        let prompt = "Use present_ui once for a tiny interactive weekend planner. Show a slider for library hours 2|1|6|1, a metric for minutes equal to hours times 60, and two checklist items for reading and writing. Do not take any external actions."
        var consumed = false
        var finished = false
        runs.onSend = { [weak runs] handlers in
            defer { finished = true }
            guard runs?.lastTools == ["present_ui"] else { throw NetworkError.invalidResponse }
            let receipt = try await client.runs.createRun(.init(conversationId: conversation.id,
                content: [.init(type: "text", text: prompt)], model: modelID, instructions: nil,
                tools: runs?.lastTools.map { .init(name: $0) }, providerStreamingEnabled: true))
            XCTAssertFalse(consumed)
            await handlers.onRunCreated?(receipt)
            XCTAssertTrue(consumed)
            for _ in 0..<90 {
                try await Task.sleep(for: .seconds(1))
                let run = try await client.runs.getRun(receipt.runId)
                if run.status == .failed || run.status == .cancelled { throw NetworkError.invalidResponse }
                guard run.status == .completed else { continue }
                let messages = try await client.conversations.fetchMessages(chatId: conversation.id)
                let message = try XCTUnwrap(messages.last { $0.role == "assistant" && $0.content.contains(where: \.isCompletedAnswer) })
                let answer = try XCTUnwrap(MessageAnswers(ChatMessage(apiMessage: message)).entries.values.first?.answer)
                XCTAssertTrue(answer.nodes.contains { $0.kind == .slider })
                XCTAssertTrue(answer.nodes.contains { $0.kind == .checklist })
                XCTAssertTrue(answer.resolved([:]).contains { $0.kind == .metric && $0.value == "120" })
                return .init(runId: receipt.runId, conversationId: conversation.id, resultMessageId: message.id,
                    content: [], text: "", intermediateMessages: [], reasoningText: "", finalStatus: .completed,
                    result: nil, terminalPayload: nil, pendingApproval: nil)
            }
            throw NetworkError.noData
        }
        vm.sendMessage(draftText: prompt, instructions: nil, settings: settings, answerScope: { suite },
                       requestedAccount: suite, onConsumeDraft: { consumed = true })
        for _ in 0..<500 where !finished { try await Task.sleep(for: .milliseconds(200)) }
        XCTAssertTrue(finished)
        XCTAssertTrue(consumed)
        XCTAssertNil(vm.errorMessage)
    }
    #endif

    func testIdentityHiddenToolsAndInvalidInputs() throws {
        var item = call("one", [node("a")])
        XCTAssertEqual(ChatContentVisibility.items(in: message([item]), intermediate: false, reasoning: false, tools: false), [item])
        item.status = "running"
        XCTAssertFalse(item.isCompletedAnswer)
        item.status = "completed"
        item.toolId = "other"
        XCTAssertFalse(item.isCompletedAnswer)
        item.toolId = "interactiveAnswers"
        item.functionName = "other"
        XCTAssertFalse(item.isCompletedAnswer)
        let good = result([node("a")])
        for marker in ["redactions", "collapsed"] {
            for flag in [JSONValue.bool(false), .null, .array([.string("redacted")])] {
                var envelope = try XCTUnwrap(good.objectValue)
                envelope[marker] = flag
                XCTAssertNil(InteractiveAnswer.parse(.object(envelope)))
            }
        }
        let bad = [
            [node("a","script")], [node("a","comparison")], [node("a"),node("a")], [node("constructor")],
            [node("a","slider","4|2|8|0")], [node("a","slider","4|2|8|1e-308")], [node("a","table")],
            [node("a",parent:"b"),node("b","column")], [node("a"),node("b",parent:"a")],
            [node("a","input",String(repeating: "👋", count: 351))],
            (0..<7).map { node("a\($0)", "column", parent: $0 == 0 ? "" : "a\($0 - 1)") },
            (0..<49).map { node("a\($0)") },
            (0..<40).map { node("a\($0)", "text", String(repeating: "a", count: 700)) }
        ]
        for nodes in bad { XCTAssertNil(InteractiveAnswer.parse(result(nodes))) }
        var unknown = try XCTUnwrap(node("a").objectValue)
        unknown["action"] = .string("send")
        XCTAssertNil(InteractiveAnswer.parse(result([.object(unknown)])))
    }

    func testBindingGrammarAndBounds() throws {
        let parsed = try XCTUnwrap(InteractiveAnswer.parse(result([
            node("price","slider","10|0|100|0.5"), node("days","input","4"), node("flag","checkbox","true"),
            node("total","metric","=({price} * {days} + 2) / -2 + {flag}"), node("note","text","Total {total}"),
            node("bad","metric","=1 / 0"), node("cycle","metric","={cycle}"), node("script","metric","=alert(1)"),
            node("long","metric",String(repeating: "{days}",count: 80)), node("unknown","text","{missing}"),
            node("deep","metric","=" + String(repeating: "-",count: 130) + "2")
        ])))
        let values = parsed.resolved([:]).map(\.value)
        XCTAssertEqual(Array(values[3...7]), ["-20", "Total -20", "—", "—", "—"])
        XCTAssertEqual(Array(values[9...10]), ["—", "—"])
        XCTAssertEqual(parsed.resolved(["price":"15","flag":"false"])[3].value, "-31")
        XCTAssertEqual(parsed.resolved(["days":"1+1"])[3].value, "—")
        XCTAssertEqual(parsed.resolved(["days":String(repeating: "z",count: 180)])[8].value.utf16.count, 1200)
    }

    func testOnlySafeChoicesAndCompatibleRevisions() throws {
        let answer = try XCTUnwrap(InteractiveAnswer.parse(result([
            node("a","options",items:["A","B"]),node("b","checklist",items:["A","B"]),
            node("c","input"),node("d","date"),node("e","slider","2|0|8|0.5"),node("f","checkbox")
        ])))
        XCTAssertEqual(answer.controls.map(\.id), ["a","b","e","f"])
        XCTAssertNil(answer.nodes[2].encodeChoice("private"))
        XCTAssertNil(answer.nodes[3].encodeChoice("2027-02-15"))
        XCTAssertEqual(answer.nodes[0].encodeChoice("6"), "1")
        XCTAssertNil(answer.nodes[0].decodeChoice("01"))
        XCTAssertNil(answer.nodes[1].decodeChoice("111"))
        XCTAssertNil(answer.nodes[4].decodeChoice("2.1"))
        XCTAssertNil(answer.nodes[4].decodeChoice("2.0"))
        XCTAssertEqual(answer.nodes[4].decodeChoice("2.5"), "2.5")
        XCTAssertNil(answer.nodes[5].decodeChoice("1"))
        let revision = try XCTUnwrap(InteractiveAnswer.parse(result([
            node("a","options",items:["B","A"]), node("b","checklist",items:["B","C","A"])
        ])))
        XCTAssertEqual(revision.nodes[0].carry("6", from: answer.nodes[0]), "5")
        XCTAssertEqual(revision.nodes[1].carry("10", from: answer.nodes[1]), "001")
    }

    func testLegacySectionsAndHistory() throws {
        let json = #"{"value":{"title":"List","version":1,"sections":[{"heading":"Done","kind":"checklist","items":[{"label":"one","detail":"","value":""},{"label":"two","detail":"","value":""}]}]}}"#
        let old = try XCTUnwrap(InteractiveAnswer.parse(JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))))
        XCTAssertEqual(old.controls.first?.id, "section0")
        let a = call("one", [node("a","checkbox")])
        let b = call("two", [node("b","checkbox")])
        let joined = message([a,b])
        let revision = message([call("rev", [node("b","checkbox")], revises:true)], id:"second")
        let history = AnswerHistory().index([joined,revision][...])
        XCTAssertEqual(history["first"]?.entries["one"]?.parts.count, 2)
        XCTAssertEqual(history["second"]?.entries["rev"]?.earlier.count, 2)
        XCTAssertEqual(history["first"]?.entries["one"]?.newer?.invocation, "rev")
        XCTAssertEqual(history["second"]?.entries["rev"]?.previous?.invocation, "one")
        let hidden = MessageContentItem(type: "reasoning_text", text: "private", url: nil)
        XCTAssertEqual(MessageAnswers(message([a,hidden,b])).entries.count, 2)
        XCTAssertEqual(MessageAnswers(message([a,call("two",[node("b","metric","={a}")])])).entries.count, 2)
    }

    func testHardStopAtFirstOverflowIncludingSmallerSubsequentCalls() {
        let calls = (1...6).map { call("\($0)", [node("x", "checkbox")]) }
        let slots = MessageAnswers(message(calls))
        XCTAssertEqual(slots.entries.count, 4)
        XCTAssertEqual(slots.firstOverflow, 5)
        let limit = call("limit", (0..<36).map { node("x\($0)") })
        let limit2 = call("next", (0..<30).map { node("y\($0)") })
        let nodes = MessageAnswers(message([limit,limit2,calls[0]]))
        XCTAssertEqual(nodes.firstOverflow, 2)
        XCTAssertEqual(nodes.admitted, ["limit"])
        let heavy = (0..<6).map { node("x\($0)", "table", items: Array(repeating: "a", count: 16)) }
        let items = MessageAnswers(message([call("a", heavy),call("b", heavy),calls[0]]))
        XCTAssertEqual(items.firstOverflow, 2)
        XCTAssertEqual(items.admitted, ["a"])
        let large = (0..<25).map { node("large\($0)", "text", String(repeating:"a",count:700)) }
        let bytes = MessageAnswers(message([call("a", large),call("b", large),calls[0]]))
        XCTAssertEqual(bytes.firstOverflow, 2)
        XCTAssertEqual(bytes.admitted, ["a"])
    }

    @MainActor
    func testDraftReviewNeverOverwritesAnotherDraftOrSends() {
        let runs = ToolStatusRunStub()
        let model = ChatViewModel(runsService: runs, id: "one")
        model.observeConversationModel(.init(.init(id: "one", title: "Chat", model: "basic")))
        XCTAssertFalse(model.insertAnswerDraft("text", in: "another"))
        XCTAssertFalse(model.insertAnswerDraft(" \n", in: "one"))
        model.activeRunId = "busy"
        XCTAssertFalse(model.insertAnswerDraft("text", in: "one"))
        model.activeRunId = nil
        let attachment = SavedImageReference(mediaId: "attached")
        model.useImageForEdit(attachment)
        XCTAssertFalse(model.insertAnswerDraft("text", in: "one"))
        model.removeSavedImage(attachment)
        XCTAssertTrue(model.insertAnswerDraft("first", in: "one"))
        XCTAssertFalse(model.insertAnswerDraft("second", in: "one"))
        XCTAssertEqual(model.composerText, "first")
        XCTAssertEqual(runs.newRuns, 0)
    }

    @MainActor
    func testConcurrentUpdateRequiresExplicitReloadAndKeepsPrivateText() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ChoiceConflictProtocol.self]
        let client = GaiaClient(endpoint: try XCTUnwrap(URL(string: "https://fixture.invalid/api/v1")),
                                session: .init(configuration: config)) { _ in "fixture" }
        let choices = AnswerChoices()
        let controls = try XCTUnwrap(InteractiveAnswer.parse(result([node("x", "checkbox"), node("privateText","input")]))).controls
        let part = AnswerPart(message: "m", invocation: "i", controls: controls)
        let target = AnswerChoices.Target(conversation: "c", parts: [part], earlier: [],
            authority: OAuthCredentialState.shared.currentAuthority, profile: ServerProfile.current)
        await choices.connect(target, client: client.conversations)
        XCTAssertEqual(choices.inputs["x"], "false")
        choices.change("privateText", "view only")
        choices.change("x", "true")
        await choices.flush()
        XCTAssertEqual(choices.status, .conflict)
        XCTAssertEqual(choices.inputs["x"], "true")
        await choices.connect(target, client: client.conversations)
        XCTAssertEqual(choices.status, .conflict)
        XCTAssertEqual(choices.inputs["x"], "true")
        await choices.retry()
        XCTAssertEqual(choices.status, .saved)
        XCTAssertEqual(choices.inputs["x"], "false")
        XCTAssertEqual(choices.inputs["privateText"], "view only")
    }

    @MainActor
    func testReappearingCardAcceptsRemoteResetWithoutWritingStaleValues() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ChoiceConflictProtocol.self]
        let endpoint = try XCTUnwrap(URL(string: "https://fixture.invalid/api/v1"))
        let first = GaiaClient(endpoint: endpoint, session: .init(configuration: config)) { _ in "fixture" }
        let choices = AnswerChoices()
        let controls = try XCTUnwrap(InteractiveAnswer.parse(result([node("x", "checkbox", "true")]))).controls
        let part = AnswerPart(message: "m", invocation: "i", controls: controls)
        let target = AnswerChoices.Target(conversation: "c", parts: [part], earlier: [],
            authority: OAuthCredentialState.shared.currentAuthority, profile: ServerProfile.current)
        await choices.connect(target, client: first.conversations)
        XCTAssertEqual(choices.inputs["x"], "false")
        choices.change("privateText", "draft")
        config.protocolClasses = [ChoiceResetProtocol.self]
        let latest = GaiaClient(endpoint: endpoint, session: .init(configuration: config)) { _ in "fixture" }
        await choices.connect(target, client: latest.conversations)
        XCTAssertEqual(choices.status, .saved)
        XCTAssertNil(choices.inputs["x"])
        XCTAssertEqual(choices.inputs["privateText"], "draft")
    }

    func testSavedDuplicateInvocationDoesNotRender() throws {
        let item = call("duplicate", [node("a")])
        let data = try JSONEncoder().encode([item,item])
        let record = try JSONDecoder().decode(Message.self, from: Data("{\"role\":\"assistant\",\"content\":".utf8) + data + Data("}".utf8))
        XCTAssertTrue(MessageAnswers(ChatMessage(apiMessage: record)).entries.isEmpty)
    }
}

private final class ChoiceResetProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "fixture.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
    override func startLoading() {
        XCTAssertEqual(request.httpMethod, "GET")
        guard let url = request.url else { return }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"revision":2,"values":{}}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class ChoiceConflictProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "fixture.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
    override func startLoading() {
        guard let url = request.url else { return }
        XCTAssertEqual(url.path, "/api/v1/conversations/c/messages/m/interactive-state/i")
        let put = request.httpMethod == "PUT"
        if put {
            var data = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 512)
                while stream.hasBytesAvailable {
                    let size = stream.read(&bytes, maxLength: bytes.count)
                    guard size > 0 else { break }
                    data.append(contentsOf: bytes.prefix(size))
                }
            }
            let state = try? JSONDecoder().decode(InteractiveAnswerState.self, from: data)
            XCTAssertEqual(state, InteractiveAnswerState(revision: 1, values: ["x":"true"]))
        }
        let body = put ? "{}" : #"{"revision":1,"values":{"x":"false"}}"#
        let response = HTTPURLResponse(url: url, statusCode: put ? 409 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
