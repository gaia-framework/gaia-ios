import GaiaSDK
import Foundation
import XCTest
@testable import Gaia

final class SubagentContractTests: ConfiguredServerTestCase {
    private var previousToken: String?
    override func setUp() {
        super.setUp()
        previousToken = KeychainHelper.getFromKeychain(key: "BEARER_TOKEN")
        KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: "isolated-subagent-test")
    }
    override func tearDown() {
        SubagentTestURLProtocol.handler = nil
        if let previousToken { KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: previousToken) }
        else { KeychainHelper.deleteFromKeychain(key: "BEARER_TOKEN") }
        super.tearDown()
    }
    @MainActor
    func testProjectConsentAndSharedReservationsAreVersioned() throws {
        let saved = #"""
        {"enabled":true,"messaging":true,"coordinationVersion":2,"presets":[{"id":"saved","projectId":"P",
         "name":"Team","revision":1,"shareKnowledge":true,"roles":[{"key":"qa","name":"QA","fallbackModels":["vendor/b","vendor/a"]}]}]}
        """#
        let catalog = try JSONDecoder().decode(AgentTeamCatalog.self, from: Data(saved.utf8))
        let legacy = try JSONDecoder().decode(AgentTeamCatalog.self, from: Data(#"{"enabled":true,"messaging":true,"coordinationVersion":1,"presets":[]}"#.utf8))
        XCTAssertFalse(TeamDraft(catalog: legacy).supportsV2)
        var team = TeamDraft(preset: catalog.presets.first, catalog: catalog)
        XCTAssertTrue(team.supportsV2)
        XCTAssertEqual(team.template?.shareKnowledge, true)
        team.tasks = [.init(key: "Task2", role: "qa", instructions: "First", acceptance: "Review", dependsOn: [])]
        let suggested = TemplateTaskDraft(newTaskIn: team)
        XCTAssertEqual(suggested.key, "Task3")
        XCTAssertEqual(suggested.role, "qa")
        team.projectId = "Other"
        XCTAssertEqual(team.template?.shareKnowledge, false)
        team.projectId = ""
        XCTAssertNil(team.template?.shareKnowledge)
        XCTAssertEqual(team.roles[0].savedRole(supportsV2: true).fallbackModels, ["vendor/b", "vendor/a"])
        XCTAssertNil(team.roles[0].savedRole(supportsV2: false).fallbackModels)
        team.roles[0].fallbackModels.append("vendor/b")
        XCTAssertFalse(team.isValid)
        team.roles[0].fallbackModels = ["a","b","c","d"]
        XCTAssertFalse(team.isValid)

        var requirements = TeamRequirements(resources: ["output"], readResources: ["input"])
        XCTAssertTrue(requirements.valid(maxAttempts: 3))
        let task = requirements.spec(key: "a", role: "qa", instructions: "Check", acceptance: "Done", dependencies: [], allowMessages: false)
        XCTAssertEqual(TemplateTaskDraft(task: task).requirements.readResources, "input")
        requirements.readResources = "input, output"
        XCTAssertFalse(requirements.valid(maxAttempts: 3))
        requirements.readResources = "a,b,c,d,e,f,g,h,i"
        XCTAssertFalse(requirements.valid(maxAttempts: 3))
    }

    @MainActor
    func testReadersCanOverlapButWritersWaitForEitherMode() throws {
        let payload = #"""
        {"objective":"Review","rootRunId":"run","revision":2,"sequence":3,"status":"active","roles":[],"notes":[],"tasks":[
            {"key":"Busy","role":"r","instructions":"I","acceptance":"A","revision":1,"state":"assigned","attempts":[],"dependsOn":[],
             "resources":["output"],"readResources":["input"]},
            {"key":"Reader","role":"r","instructions":"I","acceptance":"A","revision":1,"state":"ready","attempts":[],"dependsOn":[],"readResources":["input"]},
            {"key":"Writer","role":"r","instructions":"I","acceptance":"A","revision":1,"state":"ready","attempts":[],"dependsOn":[],"resources":["input"]},
            {"key":"Other","role":"r","instructions":"I","acceptance":"A","revision":1,"state":"ready","attempts":[],"dependsOn":[],"readResources":["output"]}
        ]}
        """#
        let board = try JSONDecoder().decode(AgentTeam.self, from: Data(payload.utf8))
        XCTAssertNil(board.assignmentBlocker(board.tasks[1]))
        XCTAssertTrue(board.assignmentBlocker(board.tasks[2])?.contains("input") == true)
        XCTAssertTrue(board.assignmentBlocker(board.tasks[3])?.contains("output") == true)
    }

    @MainActor
    func testAgentTeamDiscoveryHistoryAndReviewConflict() async throws {
        let board = #"""
        {
          "coordinationVersion":2,
          "knowledge":[{"rootRunId":"prior","taskKey":"Check","key":"summary","text":"Previous run reproduced an empty file.",
          "artifacts":[{"key":"log","version":1,"title":"Test output","text":"Zero bytes."}]}],
          "strategy":"hybrid","artifacts":[
            {"key":"sample","version":1,"title":"Empty export","text":"No rows.","taskKey":"A","childRunId":"old","createdAt":"2026-12-23T09:54:00Z","mediaIds":[]},
            {"key":"sample","version":2,"title":"Export sample","text":"Header row only.","taskKey":"A","childRunId":"child-run","createdAt":"2026-12-23T10:00:00Z","mediaIds":[]}
          ],
          "rootRunId":"parent","objective":"Investigate exports","revision":3,"status":"active","sequence":2,
          "limits":{"maxTasks":4,"maxDependencies":3,"maxAttempts":3,"maxNotes":16,"messaging":true},
          "roles":[{"key":"investigator","name":"Investigator","subagentId":"child"},{"key":"fix","name":"Engineer"},{"key":"qa","name":"Tester","subagentId":"tester"}],
          "tasks":[
            {"key":"A","role":"investigator","instructions":"Find the smallest failing input.",
             "acceptance":"Share a reproducible sample.","readResources":["schema"],"requiredArtifacts":["sample"],"requiredFindings":["summary"],"dependsOn":[],"revision":3,"state":"review","allowMessages":true,
             "attempts":[{"attempt":1,"role":"investigator","subagentId":"child","childRunId":"child-run","inputs":[],
                          "model":"vendor/a","fallbackReason":"provider_timeout","status":"completed","result":"A header without rows reproduces the issue."}]},
            {"key":"C","role":"qa","instructions":"Build a regression fixture.","acceptance":"Reproduce the failure.",
             "allowMessages":true,"resources":["report"],"readResources":["schema"],"dependsOn":[],"revision":2,"state":"assigned",
             "attempts":[{"attempt":1,"role":"qa","subagentId":"tester","childRunId":"qa-run","inputs":[],"status":"running"}]},
            {"key":"B","role":"fix","instructions":"Repair the export.","acceptance":"Verify the sample.",
             "resources":["report"],"dependsOn":["A"],"revision":1,"state":"waiting","attempts":[]}
          ],
          "notes":[{"id":"n","kind":"question","from":"A","to":"C","text":"Use the empty sample.","createdAt":"2026-12-23T09:51:00Z","senderRunId":"child-run","recipientRunId":"qa-run","deliveredAt":"2026-12-23T09:52:00Z"},
                   {"id":"s","kind":"answer","replyTo":"n","from":"C","to":"A","text":"The fixture is ready.","senderRunId":"qa-run","recipientRunId":"child-run","createdAt":"2026-12-23T09:54:00Z","deliveredAt":"2026-12-23T09:55:00Z","acknowledgedAt":"2026-12-23T09:56:00Z"}]
        }
        """#
        let first = #"{"sequence":1,"revision":1,"kind":"planned","actor":"Lead","createdAt":"2026-12-23T09:50:00Z"}"#
        let next = #"{"sequence":2,"revision":3,"kind":"review_requested","actor":"Investigator","taskKey":"A","attempt":1,"childRunId":"child-run","createdAt":"2026-12-23T10:00:00Z"}"#
        var mutations = 0
        SubagentTestURLProtocol.handler = { request in
            let result: String
            switch request.url?.lastPathComponent {
            case "agent-teams":
                result = #"{"enabled":true,"messaging":true,"coordinationVersion":2,"presets":[{"id":"saved","name":"Engineering","revision":2,"strategy":"automatic","projectId":"work","shareKnowledge":true,"roles":[{"key":"qa","name":"Tester","assistantId":"specialist","fallbackModels":["vendor/a"]},{"key":"fix","name":"Engineer"}]}]}"#
            case "models":
                result = #"{"models":[{"id":"vendor/a","name":"Swift","provider":"vendor","supportsTools":true},{"id":"alt/b","name":"Pro","provider":"alt","supportsTools":true}]}"#
            case "assistants":
                result = #"{"assistants":[{"id":"specialist","name":"Quality analyst","model":"Test model","instructions":"","createdAt":"","createdBy":"owner","description":""}]}"#
            case "parent":
                result = #"{"id":"parent","conversationId":"chat","status":"running"}"#
            case "subagents":
                result = #"{"subagents":[],"teamMode":true,"team":{"revision":3,"status":"active","objective":"Investigate exports"}}"#
            case "team":
                result = board
            case "events":
                result = request.url?.query?.contains("after=1") == true
                    ? "{\"items\":[\(first),\(next)]}" : "{\"items\":[\(first)],\"nextCursor\":1}"
            case "decisions":
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.url?.path, "/api/v1/runs/parent/team/tasks/A/decisions")
                XCTAssertNotNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
                mutations += 1
                return (409, Data(#"{"error":{"code":"team_revision_conflict"}}"#.utf8))
            default:
                throw NetworkError.invalidURL
            }
            return (200, Data(result.utf8))
        }
        let api = subagentTestClient()
        let service = SubagentsService(apiClient: api, runs: RunsService(apiClient: api))
        let group = try await service.activity(conversationId: "chat", parentRunId: "parent")
        XCTAssertTrue(group.teamMode)
        XCTAssertTrue(group.workers.isEmpty)
        let plan = TeamPlanModel()
        let observation = Task { await plan.observe(root: "parent", service: service) }
        defer { observation.cancel() }
        for _ in 0..<100 where plan.board == nil { try await Task.sleep(for: .milliseconds(25)) }
        let snapshot = try XCTUnwrap(plan.board)
        XCTAssertEqual(snapshot.tasks.last?.dependsOn, ["A"])
        XCTAssertEqual(plan.events.map(\.sequence), [1, 2])
        XCTAssertEqual(snapshot.notes.map(snapshot.deliveryStatus), ["Retrieved", "Acknowledged"])
        XCTAssertNil(snapshot.attempt(for: plan.events[0]))
        XCTAssertEqual(snapshot.stages.map { $0.map(\.key) }, [["A", "C"], ["B"]])
        XCTAssertEqual(snapshot.noteThreads.map { $0.map(\.id) }, [["n", "s"]])
        XCTAssertEqual(snapshot.availableArtifacts(for: snapshot.tasks[0]).map(\.version), [2])
        XCTAssertEqual(snapshot.strategy, "hybrid")
        XCTAssertTrue(snapshot.matchesMessage(snapshot.notes[0], query: "investigator"))
        XCTAssertTrue(snapshot.matchesMessage(snapshot.notes[0], query: "EmptY Sample"))
        XCTAssertFalse(snapshot.matchesMessage(snapshot.notes[0], query: "unrelated"))
        XCTAssertEqual(snapshot.unpublishedRequirements(for: snapshot.tasks[0]), [])
        let oldOnly = board.replacingOccurrences(of: #""childRunId":"child-run","createdAt""#, with: #""childRunId":"old","createdAt""#)
        let earlierAttempt = try JSONDecoder().decode(AgentTeam.self, from: Data(oldOnly.utf8))
        XCTAssertEqual(earlierAttempt.unpublishedRequirements(for: earlierAttempt.tasks[0]), ["sample"])
        XCTAssertEqual(snapshot.coordinationVersion, 2)
        XCTAssertEqual(snapshot.tasks.first?.attempts.first?.fallbackReason, "provider_timeout")
        XCTAssertEqual(snapshot.tasks.first?.attempts.first?.model, "vendor/a")
        let previous = try XCTUnwrap(snapshot.knowledge?.first)
        XCTAssertTrue(previous.matches("ZERO BYTES"))
        XCTAssertFalse(previous.matches("different"))
        XCTAssertEqual(previous.rootRunId, "prior")
        XCTAssertNil(snapshot.assignmentBlocker(snapshot.tasks[0]))
        XCTAssertTrue(snapshot.assignmentBlocker(snapshot.tasks[2])?.contains("report") == true)
        XCTAssertEqual(snapshot.attempt(for: plan.events[1])?.childRunId, "child-run")
        var draft = TeamTaskDraft(board: snapshot)
        draft.specialist.name = "Independent reviewer"
        draft.dependencies = ["B", "A"]
        draft.instructions = "Review the sample"
        draft.acceptance = "Verify the recovery"
        draft.messages = true
        guard case .edit(let change) = draft.command(messaging: true) else { return XCTFail("Missing task edit") }
        XCTAssertEqual(change.tasks?.first?.dependsOn, ["A", "B"])
        XCTAssertEqual(change.tasks?.first?.allowMessages, true)
        XCTAssertEqual(change.roles?.first?.key, change.tasks?.first?.role)
        XCTAssertTrue(change.roles?.first?.key.hasPrefix("manual_") == true)
        XCTAssertNil(change.roles?.first?.subagentId)
        XCTAssertEqual(draft.dependencyLimit, 2)
        draft.dependencies.insert("C")
        XCTAssertNil(draft.command(messaging: true))
        draft.dependencies = []
        draft.key = "A"
        XCTAssertNil(draft.command(messaging: true))
        let original = try XCTUnwrap(snapshot.tasks.first)
        var edit = TeamTaskDraft(board: snapshot, task: original)
        XCTAssertEqual(edit.requirements.readResources, "schema")
        XCTAssertEqual(edit.excluded, ["A", "B"])
        edit.dependencies = ["B"]
        XCTAssertNil(edit.command(messaging: true))
        let catalog = try await service.teams.catalog()
        var preset = TeamDraft(preset: catalog.presets.first, limits: snapshot.limits)
        XCTAssertEqual(preset.limit, 4)
        XCTAssertTrue(preset.isValid)
        XCTAssertEqual(preset.roles.first?.assistantId, "specialist")
        preset.roles[0].name = "Bad\u{2028}name"
        XCTAssertFalse(preset.isValid)
        #if canImport(UIKit)
        let services = try ServiceHelper.setupServices()
        let owner = SubagentActivityModel(service: service)
        let worker = Subagent(id: "child", parentRunId: "parent", rootRunId: "parent", conversationId: "child-chat",
                              state: "open", revision: 3, name: "Investigator", parentConversationId: "chat")
        let tester = Subagent(id: "tester", parentRunId: "parent", rootRunId: "parent", conversationId: "tester-chat",
                              state: "open", revision: 2, name: "Tester", parentConversationId: "chat",
                              currentRunId: "qa-run", model: "Test model", task: "Build a regression fixture.")
        let bound = SubagentActivity(parent: group.parent, workers: [worker, tester], team: group.team, teamMode: true)
        let clients = TeamClients(teams: service.teams, assistants: api.assistants, media: MediaLibraryService(apiClient: api))
        var views: [(String, AnyView)] = []
        for tab in ["Plan", "Activity"] {
            let view = NavigationStack {
                List {
                    Section { TeamViewPicker(selection: .constant(tab)) }
                    TeamPlanSections(plan: plan, group: bound, tab: tab, owner: owner,
                                     services: services, audioPlaybackAllowed: false, showActivity: { /* This fixture does not observe the callback. */ }, action: .constant(nil))
                        .id(bound.id)
                }.gaiaReadableListContent().navigationTitle("Agent Team").navigationBarTitleDisplayMode(.inline)
            }
            views.append((tab, AnyView(view)))
        }
        views.append(("Agents", AnyView(NavigationStack {
            List {
                Section { TeamViewPicker(selection: .constant("Agents")) }
                TeamRolesSection(board: snapshot, workers: bound.workers)
                ForEach(bound.workers) { agent in
                    Section {
                        NavigationLink {
                            SubagentWorkerView(worker: agent, activityOwner: owner, services: services)
                        } label: {
                            SubagentSummaryRow(worker: agent, status: agent.statusLabel, showsAssignment: true, showsRetention: false)
                        }
                    }
                }
            }.gaiaReadableListContent().navigationTitle("Agent Team").navigationBarTitleDisplayMode(.inline)
        })))
        let setting = DelegationSettings(enabled: true, mode: "team", teamId: "saved")
        views.append(("Settings", AnyView(NavigationStack {
            Form { Section("Delegation") { AgentTeamSettings(clients: clients, value: .constant(setting), projectId: "work") } }
                .gaiaReadableListContent().navigationTitle("Chat Settings").navigationBarTitleDisplayMode(.inline)
        })))
        views.append(("Roles", AnyView(TeamPresetEditor(clients: clients,
            draft: TeamDraft(preset: catalog.presets.first, catalog: catalog)) { _ in /* This fixture does not observe the callback. */ })))
        views.append(("Fallbacks", AnyView(NavigationStack {
            TeamFallbackEditor(selection: .constant(["vendor/a"]), teams: service.teams)
        })))
        views.append(("NewTask", AnyView(TemplateTaskSheet(
            team: .constant(TeamDraft(preset: catalog.presets.first, catalog: catalog)),
            task: TemplateTaskDraft(newTaskIn: TeamDraft(preset: catalog.presets.first, catalog: catalog))))))
        views.append(("TemplateLibrary", AnyView(NavigationStack { TeamLibrary(clients: clients) })))
        let context = TeamPlanSections(plan: plan, group: bound, tab: "Plan", owner: owner,
                                       services: services, audioPlaybackAllowed: false, action: .constant(nil))
        views.append(("Graph", AnyView(NavigationStack { TeamDependencyMap(board: snapshot, context: context) })))
        views.append(("Workspace", AnyView(NavigationStack {
            TeamWorkspace(board: snapshot, services: services, audioPlaybackAllowed: false)
        })))
        views.append(("Dependencies", AnyView(TeamActionSheet(
            action: TeamAction(board: snapshot, kind: .task(snapshot.tasks.last)), clients: clients) { _ in /* This fixture does not observe the callback. */ })))
        views.append(("Review", AnyView(TeamActionSheet(
            action: TeamAction(board: snapshot, kind: .review(original, .accept)), clients: clients) { _ in /* This fixture does not observe the callback. */ })))
        for (tab, view) in views {
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let previous = scene.windows.first { $0.isKeyWindow }
            let window = UIWindow(windowScene: scene)
            let host = UIHostingController(rootView: view)
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                previous?.makeKeyAndVisible()
            }
            try await Task.sleep(for: .milliseconds(750))
            let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "Agent-Team-\(tab)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        #endif
        let review = AgentTeamReview(expectedTaskRevision: 3, attempt: 1, childRunId: "child-run",
                                     decision: .accept, reason: "Sample verified")
        let unmodifiedTask = board.replacingOccurrences(of: #""revision":3,"status":"active""#,
                                                        with: #""revision":2,"status":"active""#)
        let earlier = try JSONDecoder().decode(AgentTeam.self, from: Data(unmodifiedTask.utf8))
        XCTAssertNotEqual(earlier.revision, snapshot.revision)
        let stale = AgentTeamReview(expectedTaskRevision: 3, attempt: 1, childRunId: "other-run",
                                    decision: .accept, reason: "Different run")
        await plan.submit(.decide("A", stale), on: earlier, service: service)
        XCTAssertEqual(mutations, 0)
        XCTAssertFalse(TeamPlanModel.Command.edit(change).isCurrent(on: earlier))
        await plan.submit(.decide("A", review), on: earlier, service: service)
        XCTAssertEqual(mutations, 1)
        XCTAssertFalse(plan.canRetry)
        XCTAssertEqual(plan.board?.tasks.first?.state, "review")
        XCTAssertTrue(plan.notice?.contains("plan changed") == true)
    }

    @MainActor func testHistoricalRolesAndBroadcastReceiptsAreAttemptSpecific() throws {
        let fixture = #"""
        {"rootRunId":"r","status":"active","objective":"Inspect","revision":6,"sequence":5,
         "roles":[{"key":"first","name":"Writer"},{"key":"next","name":"Reviewer"}],
         "tasks":[{"key":"A","role":"next","instructions":"Inspect","acceptance":"Approve",
           "dependsOn":[],"state":"assigned","revision":5,"allowMessages":true,
           "attempts":[{"attempt":1,"childRunId":"old","subagentId":"w1","inputs":[],"role":"first","status":"running"},
             {"attempt":2,"childRunId":"new","subagentId":"w2","inputs":[],"role":"next","status":"running"}]}],
         "notes":[
           {"id":"one","from":"B","to":"A","kind":"broadcast","text":"x","recipientRunId":"old","createdAt":"1"},
           {"id":"two","from":"B","to":"C","kind":"broadcast","text":"x","recipientRunId":"c","createdAt":"1",
            "deliveredAt":"2","acknowledgedAt":"3"},
           {"id":"three","from":"C","to":"B","kind":"assistance","text":"help","replyTo":"two","createdAt":"4"},
           {"id":"four","from":"B","to":"A","kind":"handoff","text":"next","recipientRunId":"new","createdAt":"5"}]}
        """#
        let board = try JSONDecoder().decode(AgentTeam.self, from: Data(fixture.utf8))
        XCTAssertEqual(board.assignmentLabel(taskKey: "A", childRunId: "old"), "A · Writer · Attempt 1")
        XCTAssertEqual(board.assignmentLabel(taskKey: "A", childRunId: "new"), "A · Reviewer · Attempt 2")
        XCTAssertEqual(board.assignmentLabel(taskKey: "A", childRunId: "missing"), "A")
        XCTAssertEqual(board.noteThreads.map { $0.map(\.id) }, [["one"], ["two", "three"], ["four"]])
        XCTAssertEqual(board.notes.map(board.deliveryStatus), ["Not retrieved", "Acknowledged", "Unknown", "Pending"])
    }

    @MainActor func testTeamResultContractPreservesFieldsAndRejectsUnsafeOrAmbiguousKeys() throws {
        var requirements = TeamRequirements(requests: 10, schema: AgentTeamResultSchema(
            properties: ["count": .init(type: "integer"), "valid": .init(type: "boolean")], required: ["count"]))
        XCTAssertTrue(requirements.valid(maxAttempts: 3))
        let task = requirements.spec(key: "A", role: "qa", instructions: "Count", acceptance: "Check",
                                     dependencies: [], allowMessages: true)
        let restored = TemplateTaskDraft(task: task).requirements
        XCTAssertEqual(restored.schema, requirements.schema)
        XCTAssertEqual(restored.requests, "10")
        requirements.requests = "1001"
        XCTAssertFalse(requirements.valid(maxAttempts: 3))
        requirements.requests = "1"
        requirements.expectedResult = "OK"
        XCTAssertFalse(requirements.valid(maxAttempts: 3))
        requirements.expectedResult = ""
        requirements.fields.append(.init(key: "valid"))
        XCTAssertNil(requirements.schema)
        requirements.fields[2].key = "constructor"
        XCTAssertNil(requirements.schema)
        requirements.fields[2].key = "test"
        XCTAssertTrue(requirements.valid(maxAttempts: 3))
    }

    @MainActor func testTemplateDependencyBudgetCountsOtherTasksAndAllowsEditingAtLimit() throws {
        let config = #"{"maxTasks":5,"maxDependencies":1,"maxAttempts":2,"maxNotes":30,"messaging":true}"#
        let limits = try JSONDecoder().decode(AgentTeamLimits.self, from: Data(config.utf8))
        var team = TeamDraft(limits: limits, supportsTemplates: true)
        let role = team.roles[0].id
        team.tasks = [
            .init(key: "A", role: role, instructions: "Write", acceptance: "Done", dependsOn: []),
            .init(key: "B", role: role, instructions: "Review", acceptance: "Done", dependsOn: ["A"])
        ]
        let existing = TemplateTaskDraft(task: team.tasks[1])
        XCTAssertEqual(existing.dependencyBudget(in: team), 1)
        XCTAssertNotNil(existing.validated(in: team))
        var new = TemplateTaskDraft(firstRole: role)
        new.key = "C"
        new.instructions = "Prepare"
        new.acceptance = "Done"
        XCTAssertEqual(new.dependencyBudget(in: team), 0)
        XCTAssertNotNil(new.validated(in: team))
        new.dependencies = ["B"]
        XCTAssertNil(new.validated(in: team))
    }

    @MainActor func testTemplateRejectsCyclesAndInvalidCriteriaAndPreservesPolicy() throws {
        var team = TeamDraft(supportsTemplates: true, messaging: true)
        team.name = "Audit"
        team.strictRoles = true
        team.strategy = "hybrid"
        team.roles[0].name = "Auditor"
        var a = TemplateTaskDraft(firstRole: team.roles[0].id)
        a.key = "A"
        a.instructions = "Count rows"
        a.acceptance = "Provide result"
        a.requirements.findings = "summary, summary"
        XCTAssertNil(a.validated(in: team))
        a.requirements.findings = "summary, counts"
        a.requirements.artifacts = "Report"
        a.requirements.resources = "worksheet"
        a.requirements.attempts = 2
        a.requirements.expectedResult = " 42 "
        team.tasks = [try XCTUnwrap(a.validated(in: team))]
        var b = TemplateTaskDraft(firstRole: team.roles[0].id)
        b.key = "B"
        b.instructions = "Validate"
        b.acceptance = "Pass"
        b.requirements.independent = true
        XCTAssertNil(b.validated(in: team))
        b.dependencies = ["A"]
        XCTAssertNil(b.validated(in: team))
        team.roles.append(.init(name: "Reviewer"))
        b.role = team.roles[1].id
        team.tasks.append(try XCTUnwrap(b.validated(in: team)))
        var sameRole = TemplateTaskDraft(task: team.tasks[0])
        sameRole.role = b.role
        XCTAssertNil(sameRole.validated(in: team))
        var edited = TemplateTaskDraft(task: team.tasks[0])
        XCTAssertTrue(edited.choices(in: team.tasks).isEmpty)
        edited.dependencies = ["B"]
        XCTAssertNil(edited.validated(in: team))
        let template = try XCTUnwrap(team.template)
        XCTAssertEqual(template.strategy, "hybrid")
        XCTAssertEqual(template.strictRoles, true)
        XCTAssertEqual(template.tasks?.first?.expectedResult, "42")
        XCTAssertEqual(template.tasks?.first?.requiredFindings, ["summary", "counts"])
        XCTAssertEqual(template.tasks?.first?.requiredArtifacts, ["Report"])
        XCTAssertEqual(template.tasks?.first?.resources, ["worksheet"])
        XCTAssertNil(TeamDraft().template)
    }

    @MainActor func testManualTeamStartsWithFreshWorkerAndRetriesOneExactOperation() async throws {
        var draft = TeamTaskDraft(board: nil)
        draft.objective = "Verify exports"
        draft.specialist.name = "Tester"
        draft.acceptance = "Show the sample"
        draft.instructions = "Check edge cases"
        draft.messages = true
        guard case .plan(let plan) = draft.command(messaging: false) else { return XCTFail("Missing manual plan") }
        XCTAssertEqual(plan.tasks.first?.allowMessages, false)
        XCTAssertEqual(plan.tasks.first?.role, plan.roles.first?.key)
        XCTAssertNil(plan.roles.first?.subagentId)
        var operations = [String]()
        SubagentTestURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/runs/parent/team")
            if request.httpMethod == "POST" {
                operations.append(try XCTUnwrap(request.value(forHTTPHeaderField: "Idempotency-Key")))
                if operations.count == 1 { throw URLError(.timedOut) }
            }
            return (200, Data(#"{"rootRunId":"parent","objective":"Verify exports","revision":1,"status":"active","sequence":0,"roles":[],"tasks":[],"notes":[]}"#.utf8))
        }
        let api = subagentTestClient()
        let service = SubagentsService(apiClient: api, runs: RunsService(apiClient: api))
        let model = TeamPlanModel()
        await model.observe(root: "parent", service: service, hasPlan: false)
        await model.create(plan, root: "parent", service: service)
        XCTAssertTrue(model.canRetry)
        await model.observe(root: "other", service: service, hasPlan: false)
        XCTAssertFalse(model.canStart)
        XCTAssertFalse(model.canRetry)
        await model.retry(service: service)
        XCTAssertEqual(operations.count, 1)
        await model.observe(root: "parent", service: service, hasPlan: false)
        await model.retry(service: service)
        XCTAssertEqual(operations.count, 2)
        XCTAssertEqual(Set(operations).count, 1)
        XCTAssertTrue(model.canEdit)
    }

    @MainActor func testApprovalScopeUsesStableAccountAndInvalidatesItsCacheAcrossLogout() async throws {
        let keys = ["BEARER_TOKEN", "REFRESH_TOKEN", "BEARER_TOKEN_EXPIRY"]
        let saved = keys.map { ($0, KeychainHelper.getFromKeychain(key: $0)) }
        defer {
            for (key, value) in saved {
                if let value { KeychainHelper.storeInKeychain(key: key, value: value) }
                else { KeychainHelper.deleteFromKeychain(key: key) }
            }
        }
        var account = "account-a"
        var reads = 0
        SubagentTestURLProtocol.handler = { request in
            reads += 1
            XCTAssertEqual(request.url?.path, "/api/v1/users/me")
            return (200, Data("{\"id\":\"\(account)\",\"email\":\"display-is-not-identity@example.invalid\"}".utf8))
        }
        let api = subagentTestClient()
        let first = try await api.approvalDecisionScope()
        XCTAssertEqual(first.server, "https://example.invalid/api/v1")
        XCTAssertEqual(first.accountId, "account-a")
        account = "account-b"
        let cached = try await api.approvalDecisionScope()
        XCTAssertEqual(cached, first)
        XCTAssertEqual(reads, 1)
        let authorization = api.authorizationGeneration
        let credentials = OAuthCredentialState.shared
        credentials.clear()
        // This fixture tests the scope cache, not refresh-token Keychain provisioning.
        // Reestablish the test's existing volatile bearer after the real logout authority change.
        KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: "isolated-new-subagent-account")
        XCTAssertNotEqual(api.authorizationGeneration, authorization)
        let next = try await api.approvalDecisionScope()
        XCTAssertEqual(next.accountId, "account-b")
        XCTAssertNotEqual(next.accountComponent, first.accountComponent)
        XCTAssertEqual(reads, 2)
        credentials.clear()
        do { _ = try await api.approvalDecisionScope(); XCTFail("A logged-out cache must not authorize decision storage") } catch { /* This test expects the operation to fail. */ }
        XCTAssertEqual(reads, 2)
    }
    @MainActor
    func testGatewayOutageKeepsWorkersVisibleAndClearsAfterRecovery() async throws {
        var unavailable = false
        SubagentTestURLProtocol.handler = { request in
            if unavailable {
                return (502, Data("<html><head><title>502 Bad Gateway</title></head><body>nginx</body></html>".utf8))
            }
            if request.url?.path.hasSuffix("/subagents") == true {
                return (200, Data(#"{"subagents":[{"id":"child","parentRunId":"parent","rootRunId":"parent","conversationId":"child-chat","state":"closed","revision":1,"task":"Review the requested calculation","latestUpdate":"Calculation completed."}]}"#.utf8))
            }
            return (200, Data(#"{"id":"parent","conversationId":"chat","status":"completed"}"#.utf8))
        }
        let api = subagentTestClient()
        let service = SubagentsService(apiClient: api, runs: RunsService(apiClient: api))
        let model = SubagentActivityModel(service: service)
        await model.refresh(conversationId: "chat", parentRunIds: ["parent"])
        XCTAssertEqual(model.workers.map(\.id), ["child"])
        XCTAssertNil(model.error)

        unavailable = true
        await model.refresh(conversationId: "chat", parentRunIds: ["parent"])
        XCTAssertEqual(model.workers.map(\.id), ["child"], "Keep the last loaded workers during an outage")
        XCTAssertEqual(model.error, "GAIA is temporarily unavailable. Please try again shortly.")

        #if canImport(UIKit)
        let services = try ServiceHelper.setupServices()
        let view = NavigationStack {
            SubagentOverviewView(
                activity: model, selection: .init(conversationId: "chat", parentRunId: "parent"),
                services: services, ownsDiscovery: false)
        }
        .environment(\.colorScheme, .dark)
        let host = UIHostingController(rootView: view)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousKeyWindow?.makeKeyAndVisible()
        }
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .seconds(1))
        host.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
            host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "Subagents-controlled-502-outage"
        attachment.lifetime = .keepAlways
        add(attachment)
        #endif

        unavailable = false
        await model.refresh(conversationId: "chat", parentRunIds: ["parent"])
        XCTAssertNil(model.error, "A successful refresh must remove the outage message")
        XCTAssertEqual(model.workers.map(\.id), ["child"])
    }

    func testAssistantPolicyUpdateUsesPatchAndPreservesExplicitFalse() async throws {
        SubagentTestURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "PATCH")
            XCTAssertEqual(request.url?.path, "/api/v1/assistants/policy-assistant")
            var body = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 512)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    guard count > 0 else { break }
                    body.append(contentsOf: buffer.prefix(count))
                }
            }
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual((payload["delegation"] as? [String: Bool])?["enabled"], false)
            return (200, Data(#"{"id":"policy-assistant","name":"Policy","description":"","model":"model","instructions":"Keep replies brief.","createdAt":"2026-10-22T00:00:00Z","createdBy":"test-owner","delegation":{"enabled":false}}"#.utf8))
        }
        let service = AssistantService(apiClient: subagentTestClient())
        let updated = try await service.updateDelegation(id: "policy-assistant", enabled: false)
        XCTAssertEqual(updated.id, "policy-assistant")
        XCTAssertEqual(updated.delegation?.enabled, false)
    }

    func testSixRoutesUseCanonicalEnvelopesKeysAndEncodedPaths() async throws {
        var paths: [String] = []
        var keys: [String?] = []
        SubagentTestURLProtocol.handler = { request in
            paths.append(request.url!.absoluteString)
            keys.append(request.value(forHTTPHeaderField: "Idempotency-Key"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer isolated-subagent-test")
            switch paths.count {
            case 1:
                var body = request.httpBody ?? Data()
                if let stream = request.httpBodyStream {
                    stream.open()
                    defer { stream.close() }
                    var buffer = [UInt8](repeating: 0, count: 512)
                    while stream.hasBytesAvailable {
                        let count = stream.read(&buffer, maxLength: buffer.count)
                        guard count > 0 else { break }
                        body.append(contentsOf: buffer.prefix(count))
                    }
                }
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                XCTAssertEqual(payload["name"] as? String, "Release reviewer")
                XCTAssertEqual(payload["task"] as? String, "Check")
                return (200, subagentData())
            case 3, 6: return (200, subagentData())
            case 2: return (200, Data(#"{"subagents":[],"nextCursor":"older/+?"}"#.utf8))
            case 4: return (200, runData(id: "followup"))
            case 5: return (200, Data(#"{"runs":[],"nextCursor":"earlier"}"#.utf8))
            default: throw URLError(.badServerResponse)
            }
        }
        let api = subagentTestClient()
        let service = SubagentsService(apiClient: api, runs: RunsService(apiClient: api))
        _ = try await service.spawn(parentRunId: "parent/part",
            request: SpawnSubagentRequest(name: "  Release reviewer  ", task: "Check", assistantId: "specialist"),
            operationKey: "spawn-key")
        let page = try await service.list(parentRunId: "parent/part", cursor: "older/+?", limit: 20)
        XCTAssertEqual(page.nextCursor, "older/+?")
        _ = try await service.get(id: "child/part")
        let run = try await service.followUp(id: "child/part", text: "Continue", operationKey: "same-operation")
        XCTAssertEqual(run.id, "followup")
        let history = try await service.history(id: "child/part")
        XCTAssertEqual(history.nextCursor, "earlier")
        _ = try await service.close(id: "child/part")
        XCTAssertTrue(paths[0].contains("parent%2Fpart/subagents"))
        XCTAssertTrue(paths[2].contains("child%2Fpart"))
        XCTAssertTrue(paths[3].hasSuffix("/subagents/child%2Fpart/runs"))
        XCTAssertTrue(paths[5].hasSuffix("/subagents/child%2Fpart/close"))
        let query = URLComponents(string: paths[1])!.queryItems!
        XCTAssertEqual(query.first { $0.name == "cursor" }?.value, "older/+?")
        XCTAssertEqual(keys.compactMap { $0 }, ["spawn-key", "same-operation"])
    }
    func testOrdinaryRunNeedsNoCapabilityHeaderAndDelegatedHistoryUsesFilter() async throws {
        var reads: [URLRequest] = []
        SubagentTestURLProtocol.handler = { request in
            reads.append(request)
            if request.httpMethod == "POST" {
                XCTAssertNil(request.value(forHTTPHeaderField: "X-GAIA-Capabilities"))
                return (200, Data(#"{"runId":"run","conversationId":"chat","status":"queued"}"#.utf8))
            }
            return (200, Data(#"{"runs":[]}"#.utf8))
        }
        let api = subagentTestClient()
        let runs = RunsService(apiClient: api)
        let payload = try JSONDecoder().decode(CreateRunRequest.self,
            from: Data(#"{"conversationId":"chat","content":[{"type":"text","text":"Hello"}]}"#.utf8))
        _ = try await runs.createRun(payload)
        _ = try await SubagentsService(apiClient: api, runs: runs).listActivities(conversationId: "chat")
        let query = URLComponents(url: reads[1].url!, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(query.first { $0.name == "hasSubagents" }?.value, "true")
        XCTAssertEqual(query.first { $0.name == "limit" }?.value, "200")
    }
    func testSpawnRejectsInvalidNameBeforeSendingAnyRequest() async throws {
        var requests = 0
        SubagentTestURLProtocol.handler = { _ in
            requests += 1
            return (200, subagentData())
        }
        let api = subagentTestClient()
        let service = SubagentsService(apiClient: api, runs: RunsService(apiClient: api))
        for name in [" ", "one\ttwo", String(repeating: "😀", count: 41)] {
            do {
                _ = try await service.spawn(parentRunId: "parent",
                    request: SpawnSubagentRequest(name: name, task: "Inspect"), operationKey: "spawn-key")
                XCTFail("An invalid name must not be admitted")
            } catch SubagentRequestError.invalidName { /* This test expects the operation to fail. */ }
        }
        XCTAssertEqual(requests, 0)
    }
    func testSettingsOmitLegacyOverridesAndRetainExplicitFalseAndRunLineage() throws {
        let old = try JSONDecoder().decode(Chat.self, from: Data(#"{"id":"chat","title":"Chat","model":"model"}"#.utf8))
        XCTAssertNil(old.delegation)
        var encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
        XCTAssertNil(encoded["delegation"])
        let disabled = Chat(id: "chat", title: "Chat", model: "model", delegation: DelegationSettings(enabled: false))
        encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(disabled)) as! [String: Any]
        XCTAssertEqual((encoded["delegation"] as? [String: Bool])?["enabled"], false)
        let run = try JSONDecoder().decode(RunDTO.self, from: runData(id: "child-run"))
        XCTAssertEqual(run.subagentId, "child")
        let future = try JSONDecoder().decode(Subagent.self, from: subagentData(state: "future-state"))
        XCTAssertEqual(future.state, "future-state")
        XCTAssertNil(future.closedAt)
    }
    func testInvalidLimitAndMissingOperationKeyFailBeforeTransport() async {
        let api = subagentTestClient()
        let service = SubagentsService(apiClient: api, runs: RunsService(apiClient: api))
        do { _ = try await service.list(parentRunId: "parent", limit: 101); XCTFail("Expected bounded page") } catch { /* This test expects the operation to fail. */ }
        do { _ = try await service.followUp(id: "child", text: "Continue", operationKey: ""); XCTFail("Expected operation key") } catch { /* This test expects the operation to fail. */ }
    }
}

final class SubagentNameTests: XCTestCase {
    func testAssignmentPillsGiveTerminalAndQueuedDetailsTheCorrectTone() throws {
        func run(_ status: String, _ detail: String? = nil) throws -> RunDTO {
            var object = ["id": "run", "conversationId": "child", "status": status]
            object["statusDetail"] = detail
            return try JSONDecoder().decode(RunDTO.self, from: JSONSerialization.data(withJSONObject: object))
        }
        XCTAssertEqual(SubagentAssignmentStatus.tone(try run("completed", "waiting_for_approval")), "success")
        XCTAssertEqual(SubagentAssignmentStatus.tone(try run("failed", "waiting_for_recovery")), "danger")
        XCTAssertEqual(SubagentAssignmentStatus.tone(try run("cancelled", "cancelling")), "neutral")
        for detail in ["waiting_for_approval", "waiting_for_voice_context", "waiting_for_recovery", "waiting_for_budget", "cancelling"] {
            XCTAssertEqual(SubagentAssignmentStatus.tone(try run("queued", detail)), "warning")
            XCTAssertEqual(SubagentAssignmentStatus.tone(try run("running", detail)), "warning")
        }
        for detail in ["waiting_for_workspace", "waiting_for_subagents"] {
            XCTAssertEqual(SubagentAssignmentStatus.tone(try run("running", detail)), "info")
        }
        for detail in ["queued_subagent", "queued_backpressure", "future_status"] {
            XCTAssertEqual(SubagentAssignmentStatus.tone(try run("queued", detail)), "neutral")
        }
        XCTAssertEqual(SubagentAssignmentStatus.label(try run("running", "waiting_for_subagents")), "Waiting for subagents")
        XCTAssertEqual(SubagentAssignmentStatus.outcome(try run("running")), "Result will appear when the work finishes.")
        XCTAssertEqual(SubagentAssignmentStatus.outcome(try run("cancelled")), "Stopped before a final result was saved.")
    }

    func testAssignmentTranscriptPreservesCanonicalOrderAndRejectsForeignRun() throws {
        let worker = Subagent(id: "worker", parentRunId: "parent", rootRunId: "parent", conversationId: "child", state: "open", revision: 1)
        let run = try JSONDecoder().decode(RunDTO.self, from: Data(#"{"id":"run","conversationId":"child","subagentId":"worker","status":"completed","triggerMessageId":"request","resultMessageId":"answer"}"#.utf8))
        let messages = [ChatMessage(id: "request", message: "Instruction", isUser: true),
            ChatMessage(id: "tool", message: "Progress", isUser: false, runId: "run"),
            ChatMessage(id: "foreign", message: "Other task", isUser: false, runId: "other"),
            ChatMessage(id: "answer", message: "Answer", isUser: false)]
        XCTAssertEqual(SubagentChatHistory.messages(for: run, worker: worker, messages: messages).map(\.id), ["request", "tool", "answer"])
        let foreign = try JSONDecoder().decode(RunDTO.self, from: Data(#"{"id":"run","conversationId":"elsewhere","status":"completed"}"#.utf8))
        XCTAssertTrue(SubagentChatHistory.messages(for: foreign, worker: worker, messages: messages).isEmpty)
    }

    func testProgressStaysAfterItsExactCanonicalReportToolAndBeforeTheAnswer() throws {
        var worker = Subagent(id: "worker", parentRunId: "parent", rootRunId: "parent", conversationId: "child", state: "open", revision: 1)
        worker.reports = [SubagentProgressReport(id: "report", subagentId: "worker", childRunId: "run", parentRunId: "parent", sequence: 1, message: "Progress", createdAt: "2026-10-24T20:00:00Z")]
        let run = try JSONDecoder().decode(RunDTO.self, from: Data(#"{"id":"run","conversationId":"child","subagentId":"worker","parentRunId":"parent","status":"completed"}"#.utf8))
        let result: JSONValue = .object(["value": .object(["id": .string("report"), "subagentId": .string("worker"), "childRunId": .string("run"), "parentRunId": .string("parent")])])
        let tool = MessageContentItem(type: "tool_invocation", text: nil, url: nil, functionName: "subagent_report", status: "completed", displayResult: result)
        let message = ChatMessage(id: "answer", message: "", isUser: false, content: [tool, MessageContentItem(type: "text", text: "Answer", url: nil)], runId: "run")
        let presented = SubagentChatHistory.presenting([message], worker: worker, runs: [run])
        XCTAssertEqual(presented[0].content.map(\.type), ["tool_invocation", "text", "text"])
        XCTAssertEqual(presented[0].content[1].text, "Progress")
        XCTAssertEqual(presented[0].content[2].text, "Answer")
        XCTAssertEqual(message.content.count, 2)
        XCTAssertEqual(SubagentChatHistory.presenting(presented, worker: worker, runs: [run]), presented)
        var foreign = message; foreign.runId = "foreign"
        XCTAssertEqual(SubagentChatHistory.presenting([foreign], worker: worker, runs: [run])[0].content.count, 2)
    }

    func testConversationOverviewDeduplicatesWorkersByRevisionAndKeepsResponseMembership() throws {
        func parent(_ id: String, chat: String = "chat") throws -> RunDTO {
            try JSONDecoder().decode(RunDTO.self, from: Data("{\"id\":\"\(id)\",\"conversationId\":\"\(chat)\",\"status\":\"completed\"}".utf8))
        }
        var original = Subagent(id: "worker", parentRunId: "first", rootRunId: "first", conversationId: "private", state: "open", revision: 1)
        original.parentConversationId = "chat"; original.name = "Original name"; original.task = "First task"
        original.currentRunId = "first-child"; original.currentRunStatus = "running"
        var latest = Subagent(id: "worker", parentRunId: "first", rootRunId: "first", conversationId: "private", state: "closed", revision: 3)
        latest.parentConversationId = "chat"; latest.name = "Database reviewer"; latest.task = "Latest task"
        latest.latestRunId = "latest-child"; latest.latestRunStatus = "completed"
        let secondWorker = Subagent(id: "second-worker", parentRunId: "second", rootRunId: "second", conversationId: "second-private", state: "open", revision: 1)
        var foreign = original; foreign.parentConversationId = "elsewhere"; foreign.name = "Foreign"
        let activities = [SubagentActivity(parent: try parent("first"), workers: [original, original]),
            SubagentActivity(parent: try parent("second"), workers: [latest, secondWorker]),
            SubagentActivity(parent: try parent("foreign", chat: "elsewhere"), workers: [foreign])]
        let all = SubagentInspectionSelection(conversationId: "chat").workers(in: activities)
        XCTAssertEqual(all.map(\.id), ["worker", "second-worker"])
        XCTAssertEqual(all.first?.title, "Database reviewer")
        XCTAssertEqual(all.first?.taskSummary, "Latest task")
        XCTAssertEqual(all.first?.statusLabel, "Closed")
        XCTAssertNil(all.first?.retentionNotice(status: "Closed"))
        let response = SubagentInspectionSelection(conversationId: "chat", parentRunId: "first").workers(in: activities)
        XCTAssertEqual(response.map(\.id), ["worker"])
        let focus = SubagentInspectionSelection(conversationId: "chat", parentRunId: "first")
        XCTAssertEqual(focus.overviewWorkers(in: activities).map(\.id), all.map(\.id))
        XCTAssertEqual(focus.focusedParent(for: all[0], in: activities), "first")
        XCTAssertNil(focus.focusedParent(for: all[1], in: activities))
        XCTAssertEqual(SubagentInspectionSelection(conversationId: "chat", parentRunId: "missing").overviewWorkers(in: activities).count, 2)
        XCTAssertEqual(response.first?.revision, 3)
        XCTAssertEqual(SubagentActivitySummary(activities: Array(activities.prefix(2))).activeCount, 0)
        XCTAssertTrue(SubagentInspectionSelection(conversationId: "chat", parentRunId: "missing").workers(in: activities).isEmpty)
    }

    func testCanonicalWorkerRejectsChangedLineageAndUsesActivityOnlyToBreakRevisionTies() throws {
        let parent = try JSONDecoder().decode(RunDTO.self, from: Data(#"{"id":"parent","conversationId":"chat","status":"running"}"#.utf8))
        var worker = Subagent(id: "worker", parentRunId: "parent", rootRunId: "parent", conversationId: "private", state: "open", revision: 2)
        worker.lastActivityAt = "2026-10-23T12:00:00Z"
        var later = worker; later.lastActivityAt = "2026-10-23T13:00:00Z"; later.name = "Latest"
        var stale = worker; stale.name = "Stale"; stale.lastActivityAt = "2026-10-23T14:00:00Z"
        // A higher timestamp on an older revision cannot revive old state.
        let staleJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(stale)) as! [String: Any]
        var staleObject = staleJSON; staleObject["revision"] = 1
        stale = try JSONDecoder().decode(Subagent.self, from: JSONSerialization.data(withJSONObject: staleObject))
        let conflicting = Subagent(id: "worker", parentRunId: "different", rootRunId: "different", conversationId: "foreign-private", state: "open", revision: 99)
        let result = SubagentActivity.canonicalWorkers(in: [SubagentActivity(parent: parent, workers: [worker, later, stale, conflicting])])
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.name, "Latest")
        XCTAssertEqual(result.first?.conversationId, "private")
        var freshStatus = later; freshStatus.name = nil
        freshStatus.latestRunId = "finished"; freshStatus.latestRunStatus = "completed"
        let refreshed = SubagentActivity.canonicalWorkers(in: [SubagentActivity(parent: parent, workers: [later, freshStatus])])
        XCTAssertEqual(refreshed.first?.statusLabel, "Completed")
        XCTAssertEqual(refreshed.first?.name, "Latest")
    }

    func testAssignmentPreviewUsesAnswerInsteadOfReasoningOrProgress() {
        let content = [
            MessageContentItem(type: "reasoning_text", text: "Planning backup checks", url: nil),
            MessageContentItem(type: "intermediate_text", text: "Still working", url: nil),
            MessageContentItem(type: "tool_invocation", text: "Tool details", url: nil),
            MessageContentItem(type: "text", text: "  **Verify backups.**  ", url: nil),
            MessageContentItem(type: "text", text: "Test restoration.", url: nil)
        ]
        XCTAssertEqual(SubagentAssignment.previewText(content), "**Verify backups.** Test restoration.")
        XCTAssertEqual(SubagentAssignment.previewText(Array(content.prefix(3))), "")
        XCTAssertEqual(SubagentAssignment.previewText(nil), "")
        XCTAssertEqual(content.first?.text, "Planning backup checks")
    }

    func testAssignmentHistoryUsesExactInstructionAndResultIDsForEachRun() throws {
        let worker = Subagent(id: "worker", parentRunId: "original", rootRunId: "original", conversationId: "private", state: "open", revision: 2)
        let runs = try JSONDecoder().decode([RunDTO].self, from: Data(#"[{"id":"old","conversationId":"private","subagentId":"worker","parentRunId":"original","status":"completed","triggerMessageId":"old-instruction","resultMessageId":"old-result"},{"id":"new","conversationId":"private","subagentId":"worker","parentRunId":"later","status":"failed","triggerMessageId":"new-instruction","resultMessageId":"new-result","errorMessage":"New failure"}]"#.utf8))
        let messages = [ChatMessage(id: "new-result", message: "New result", isUser: false, runId: "new"),
            ChatMessage(id: "old-instruction", message: "Original task", isUser: true),
            ChatMessage(id: "old-result", message: "Original result", isUser: false, runId: "old"),
            ChatMessage(id: "new-instruction", message: "Later task", isUser: true)]
        let history = SubagentAssignment.history(worker: worker, runs: runs + [runs[0]], messages: messages)
        XCTAssertEqual(history.map(\.id), ["old", "new"])
        XCTAssertEqual(history[0].instruction?.compactMap(\.text), ["Original task"])
        XCTAssertEqual(history[0].result?.compactMap(\.text), ["Original result"])
        XCTAssertEqual(history[0].run.parentRunId, "original")
        XCTAssertEqual(history[0].run.status, .completed)
        XCTAssertEqual(history[1].instruction?.compactMap(\.text), ["Later task"])
        XCTAssertEqual(history[1].result?.compactMap(\.text), ["New result"])
        XCTAssertEqual(history[1].run.parentRunId, "later")
        XCTAssertEqual(history[1].run.status, .failed)
    }

    func testAssignmentHistoryLeavesMissingOrMismatchedMessagesUnavailableAndPreservesArtifacts() throws {
        var worker = Subagent(id: "worker", parentRunId: "parent", rootRunId: "parent", conversationId: "private", state: "open", revision: 2)
        worker.task = "Current task must not fill history"; worker.latestUpdate = "Current result must not fill history"
        let runs = try JSONDecoder().decode([RunDTO].self, from: Data(#"[{"id":"old","conversationId":"private","status":"completed","triggerMessageId":"missing","resultMessageId":"wrong-run"},{"id":"new","conversationId":"private","status":"completed","triggerMessageId":"wrong-role","resultMessageId":"artifact"},{"id":"foreign","conversationId":"foreign","status":"completed"},{"id":"other-worker","conversationId":"private","subagentId":"different-worker","status":"completed"}]"#.utf8))
        let artifact = MessageContentItem(type: "image", text: nil, url: nil, mediaId: "original-image")
        let messages = [ChatMessage(id: "wrong-run", message: "Wrong result", isUser: false, runId: "new"),
            ChatMessage(id: "wrong-role", message: "Not an instruction", isUser: false),
            ChatMessage(id: "artifact", message: "", isUser: false, content: [artifact], runId: "new"),
            ChatMessage(id: "unrelated", message: "Latest available result", isUser: false)]
        let history = SubagentAssignment.history(worker: worker, runs: runs, messages: messages)
        XCTAssertEqual(history.map(\.id), ["old", "new"])
        XCTAssertNil(history[0].instruction); XCTAssertNil(history[0].result)
        XCTAssertNil(history[1].instruction)
        XCTAssertEqual(history[1].result, [artifact])
    }

    func testRetainedAssignmentStatusAndReuseRemainSeparateFromLatestUpdate() {
        var worker = Subagent(id: "worker", parentRunId: "parent", rootRunId: "parent", conversationId: "child", state: "open", revision: 1)
        worker.latestUpdate = "A detailed result with its own wording."
        for (latest, expected) in [(nil, "Ready"), ("running", "Ready"), ("completed", "Completed"), ("cancelled", "Stopped"), ("failed", "Needs attention")] as [(String?, String)] {
            worker.latestRunId = latest == nil ? nil : "previous"
            worker.latestRunStatus = latest
            worker.latestRunStatusDetail = "waiting_for_approval"
            XCTAssertEqual(worker.statusLabel, expected)
            XCTAssertEqual(worker.retentionNotice(status: worker.statusLabel), "Retained in this conversation and available for another assignment.")
            XCTAssertEqual(worker.latestUpdate, "A detailed result with its own wording.")
        }
        worker.currentRunId = "next"
        worker.currentRunStatus = "running"
        for (detail, expected) in [("streaming", "Working"), ("queued_subagent", "Queued"), ("waiting_for_approval", "Needs approval"), ("waiting_for_subagents", "Waiting")] {
            worker.currentRunStatusDetail = detail
            XCTAssertEqual(worker.statusLabel, expected)
            XCTAssertEqual(worker.retentionNotice(status: worker.statusLabel), "Reusable in this conversation after the current assignment.")
        }
        let closed = Subagent(id: "worker", parentRunId: "parent", rootRunId: "parent", conversationId: "child", state: "closed", revision: 2)
        XCTAssertEqual(closed.statusLabel, "Closed")
        XCTAssertNil(closed.retentionNotice(status: closed.statusLabel))
    }

    func testNamedWorkerSeparatesTaskAndLatestActivityAndLegacyFallbackDoesNotDuplicateTask() throws {
        let legacy = Data(#"""
            {"id":"child","parentRunId":"parent","rootRunId":"parent",
             "conversationId":"child-chat","state":"open","revision":1}
            """#.utf8)
        var worker = try JSONDecoder().decode(Subagent.self, from: legacy)
        XCTAssertNil(worker.name)
        XCTAssertEqual(worker.displayName, "Worker CHILD")
        XCTAssertEqual(worker.title, "Subagent")
        worker.task = "  Inspect the database  "
        XCTAssertEqual(worker.title, "Inspect the database")
        XCTAssertNil(worker.taskSummary)
        worker.name = "  Database reviewer  "
        worker.latestUpdate = "Authentication checked"
        XCTAssertEqual(worker.title, "Database reviewer")
        XCTAssertEqual(worker.displayName, "Database reviewer")
        XCTAssertEqual(worker.taskSummary, "Inspect the database")
        XCTAssertEqual(worker.latestUpdate, "Authentication checked")
        let decoded = try JSONDecoder().decode(Subagent.self, from: JSONEncoder().encode(worker))
        XCTAssertEqual(decoded.name, worker.name)
        worker.task = "Database reviewer"
        XCTAssertNil(worker.taskSummary)
        worker.name = " \n "
        XCTAssertEqual(worker.title, "Database reviewer")
        XCTAssertNil(worker.taskSummary)
    }

    func testNameValidationUsesTrimmedUTF16LimitAndRejectsControlsAndLineSeparators() {
        XCTAssertEqual(Subagent.validatedName("  Database reviewer  "), "Database reviewer")
        XCTAssertEqual(Subagent.validatedName("\u{FEFF}Database reviewer\u{FEFF}"), "Database reviewer")
        XCTAssertEqual(Subagent.validatedName("\tDatabase reviewer\n"), "Database reviewer")
        XCTAssertEqual(Subagent.validatedName(String(repeating: "a", count: 80)), String(repeating: "a", count: 80))
        XCTAssertEqual(Subagent.validatedName(String(repeating: "😀", count: 40)), String(repeating: "😀", count: 40))
        for invalid in ["", " \n ", String(repeating: "a", count: 81), String(repeating: "😀", count: 41),
            "one\ttwo", "one\rtwo", "one\ntwo", "one\u{0000}two", "one\u{0085}two",
            "\u{0085}reviewer", "reviewer\u{0085}", "one\u{2028}two", "one\u{2029}two"] {
            XCTAssertNil(Subagent.validatedName(invalid))
        }
    }
}

final class SubagentApprovalPresentationTests: XCTestCase {
    func testFreshSameRunRecoveryClearsAnOlderOverviewApproval() throws {
        var worker = Subagent(id: "worker", parentRunId: "parent", rootRunId: "parent", conversationId: "child", state: "open", revision: 1)
        worker.currentRunId = "run"; worker.currentRunStatus = "running"; worker.currentRunStatusDetail = "waiting_for_approval"
        let running = try JSONDecoder().decode(RunRecoveryResponse.self,
            from: Data(#"{"runId":"run","conversationId":"child","status":"running","latestSequence":4}"#.utf8))
        let completed = try JSONDecoder().decode(RunRecoveryResponse.self,
            from: Data(#"{"runId":"run","conversationId":"child","status":"completed","statusDetail":"waiting_for_approval","latestSequence":5}"#.utf8))
        let other = try JSONDecoder().decode(RunRecoveryResponse.self,
            from: Data(#"{"runId":"other","conversationId":"child","status":"completed","latestSequence":5}"#.utf8))
        XCTAssertEqual(worker.inspectionStatus(recovery: running, acknowledgment: nil), "Working")
        XCTAssertEqual(worker.inspectionStatus(recovery: completed, acknowledgment: nil), "Completed")
        XCTAssertEqual(worker.inspectionStatus(recovery: other, acknowledgment: nil), "Needs approval")
        XCTAssertEqual(worker.statusLabel, "Needs approval")
    }

    func testAcknowledgmentStatusStaysBoundToTheExactRunAndRequest() throws {
        var worker = Subagent(id: "worker", parentRunId: "parent", rootRunId: "parent", conversationId: "child", state: "open", revision: 1)
        worker.currentRunId = "run"; worker.currentRunStatus = "running"; worker.currentRunStatusDetail = "waiting_for_approval"
        let recovery = try JSONDecoder().decode(RunRecoveryResponse.self,
            from: Data(#"{"runId":"run","conversationId":"child","status":"running","statusDetail":"waiting_for_approval","latestSequence":4,"pendingApproval":{"approvalRequestId":"approval","checkpointId":"checkpoint","summary":"Review","status":"pending","createdAt":"","gatedToolCalls":[{"providerCallId":"generic-call","toolName":"calculator","summary":"Calculate the requested result"}]}}"#.utf8))
        func receipt(_ run: String, _ request: String) -> RunApprovalAcknowledgment {
            RunApprovalAcknowledgment(runId: run, approvalRequestId: request, toolStatus: "approved", tools: [])
        }
        XCTAssertEqual(worker.inspectionStatus(recovery: recovery, acknowledgment: receipt("run", "approval")), "Confirming decision")
        XCTAssertEqual(worker.inspectionStatus(recovery: recovery, acknowledgment: receipt("other", "approval")), "Needs approval")
        XCTAssertEqual(worker.inspectionStatus(recovery: recovery, acknowledgment: receipt("run", "other")), "Needs approval")
        worker.latestRunId = "run"; worker.latestRunStatus = "running"; worker.currentRunId = nil
        XCTAssertEqual(worker.inspectionStatus(recovery: recovery, acknowledgment: receipt("run", "approval")), "Ready")
    }
}

@MainActor final class SubagentAcknowledgmentStateTests: ConfiguredServerTestCase {
    func testSavedIntermediateMessagesKeepTheirAssignmentMembership() throws {
        let worker = Subagent(id: "worker", parentRunId: "parent", rootRunId: "parent",
            conversationId: "child", state: "open", revision: 1)
        let run = try JSONDecoder().decode(RunDTO.self, from: Data(#"{"id":"first","conversationId":"child","subagentId":"worker","status":"completed","triggerMessageId":"request","resultMessageId":"answer"}"#.utf8))
        let messages = try JSONDecoder().decode([Message].self, from: Data(#"[{"id":"request","role":"user","conversationId":"child","content":[]},{"id":"progress","role":"assistant","conversationId":"child","runId":"first","content":[{"type":"intermediate_text","text":"First assignment progress"}]},{"id":"answer","role":"assistant","conversationId":"child","content":[]},{"id":"later-progress","role":"assistant","conversationId":"child","runId":"second","content":[]}]"#.utf8))
        let projected = SubagentWorkerModel.project(SubagentDetail(worker: worker, runs: [run],
            messages: messages, recovery: nil))
        XCTAssertEqual(projected.first { $0.id == "progress" }?.runId, "first")
        XCTAssertEqual(projected.first { $0.id == "later-progress" }?.runId, "second")
        XCTAssertEqual(projected.first { $0.id == "answer" }?.runId, "first", "Legacy results keep identity fallback")
        XCTAssertEqual(SubagentChatHistory.messages(for: run, worker: worker, messages: projected).map(\.id),
            ["request", "progress", "answer"])
    }

    func testSavedResultWithoutRunIdKeepsCompletedToolsWhenStalePartialAndAcknowledgmentArrive() async throws {
        for decision in [RunApprovalDecisionInFlight.approving, .rejecting] {
            let service = SubagentTestService()
            let run = try JSONDecoder().decode(RunDTO.self,
                from: Data(#"{"id":"run","conversationId":"child-chat","status":"running","resultMessageId":"saved-result"}"#.utf8))
            let saved = try JSONDecoder().decode(Message.self, from: Data(#"{"id":"saved-result","conversationId":"child-chat","role":"assistant","content":[{"type":"tool_invocation","contentItemId":"done-content","toolInvocationId":"ti_done","functionName":"calculator","status":"completed","displayResult":"retained canonical result"},{"type":"tool_invocation","contentItemId":"pending-content","toolInvocationId":"ti_pending","functionName":"calculator","status":"requires_approval"},{"type":"tool_invocation","contentItemId":"unrelated-content","toolInvocationId":"ti_unrelated","functionName":"calculator","status":"requires_approval"}]}"#.utf8))
            XCTAssertNil(saved.runId, "Canonical saved messages need not carry Run membership")
            service.recovery = try JSONDecoder().decode(RunRecoveryResponse.self, from: Data(#"{"runId":"run","conversationId":"child-chat","status":"running","statusDetail":"waiting_for_approval","latestSequence":4,"partialMessage":{"messageId":"saved-result","contentItems":[{"type":"tool_invocation","contentItemId":"done-content","toolInvocationId":"ti_done","functionName":"calculator","status":"requires_approval"},{"type":"tool_invocation","contentItemId":"pending-content","toolInvocationId":"ti_pending","functionName":"calculator","status":"requires_approval"}]},"pendingApproval":{"approvalRequestId":"approval","checkpointId":"checkpoint","summary":"Review","status":"pending","createdAt":"","gatedToolCalls":[{"providerCallId":"generic-call","toolName":"calculator","summary":"Calculate the requested result"}]}}"#.utf8))
            let detail = SubagentDetail(worker: service.worker, runs: [run], messages: [saved], recovery: service.recovery)
            let projected = SubagentWorkerModel.project(detail)
            XCTAssertEqual(projected.first?.runId, "run")
            XCTAssertEqual(projected.first?.content.map(\.status), ["completed", "requires_approval", "requires_approval"])
            XCTAssertEqual(projected.first?.content.first?.displayResult, .string("retained canonical result"))
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let review = VoiceTaskReview(runs: service, decisions: VoiceApprovalDecisionStore(directory: directory))
            await review.refresh(runIds: ["run"], conversationId: "child-chat")
            await review.decide(runId: "run", approvalId: "approval", decision: decision)
            let acknowledged = review.applyingAcknowledgments(to: projected)
            XCTAssertEqual(acknowledged.first?.content.map(\.status), ["completed", decision == .approving ? "approved" : "rejected", "requires_approval"])
            XCTAssertEqual(acknowledged.first?.content.first?.displayResult, .string("retained canonical result"))
            XCTAssertEqual(service.decisions, [decision.rawValue])
            // The same saved result binding works after the current partial is absent.
            XCTAssertEqual(SubagentWorkerModel.project(SubagentDetail(worker: service.worker, runs: [run], messages: [saved], recovery: nil)).first?.runId, "run")
        }
    }

    func testAcknowledgedDecisionsClearGroupAttentionAfterBackAndStaleOverviewRefresh() async throws {
        for decision in [RunApprovalDecisionInFlight.approving, .rejecting] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = VoiceApprovalDecisionStore(directory: directory)
            let service = SubagentTestService()
            service.worker.currentRunId = "run"; service.worker.currentRunStatus = "running"
            service.worker.currentRunStatusDetail = "waiting_for_approval"
            func recovery(_ request: String, sequence: Int = 4) throws -> RunRecoveryResponse {
                try JSONDecoder().decode(RunRecoveryResponse.self, from: Data("""
                {"runId":"run","conversationId":"child-chat","status":"running","statusDetail":"waiting_for_approval","latestSequence":\(sequence),"pendingApproval":{"approvalRequestId":"\(request)","checkpointId":"checkpoint","summary":"Review","status":"pending","createdAt":"","gatedToolCalls":[{"providerCallId":"generic-call","toolName":"calculator","summary":"Calculate the requested result"}]}}
                """.utf8))
            }
            service.recovery = try recovery("approval")
            let parent = try JSONDecoder().decode(RunDTO.self, from: Data(#"{"id":"parent","conversationId":"chat","status":"running"}"#.utf8))
            service.readActivities = { [SubagentActivity(parent: parent, workers: [service.worker])] }
            let groups = SubagentActivityModel(service: service, decisions: store)
            await groups.refresh(conversationId: "chat")
            XCTAssertEqual(groups.statusLabel(for: service.worker), "Needs approval")
            XCTAssertTrue(groups.needsAttention)
            let review = VoiceTaskReview(runs: service, decisions: store)
            await review.refresh(runIds: ["run"], conversationId: "child-chat")
            await review.decide(runId: "run", approvalId: "approval", decision: decision)
            review.clear() // The selected inspector has departed; the group list owns its presentation.
            await groups.refresh(conversationId: "chat")
            XCTAssertEqual(groups.statusLabel(for: service.worker), "Confirming decision")
            XCTAssertFalse(groups.needsAttention)
            XCTAssertEqual(SubagentActivitySummary(activities: groups.activities, status: groups.statusLabel(for:)).approvalCount, 0)
            XCTAssertEqual(SubagentActivitySummary(activities: groups.activities, status: groups.statusLabel(for:)).activeCount, 1)
            let reopened = SubagentActivityModel(service: service, decisions: VoiceApprovalDecisionStore(directory: directory))
            await reopened.refresh(conversationId: "chat")
            XCTAssertEqual(reopened.statusLabel(for: service.worker), "Confirming decision")
            service.recovery = try recovery("next-approval", sequence: 5)
            await reopened.refresh(conversationId: "chat")
            XCTAssertEqual(reopened.statusLabel(for: service.worker), "Needs approval")
            XCTAssertTrue(reopened.needsAttention)
            XCTAssertEqual(service.decisions, [decision.rawValue])
            service.recovery = try JSONDecoder().decode(RunRecoveryResponse.self,
                from: Data(#"{"runId":"run","conversationId":"child-chat","status":"running","latestSequence":6}"#.utf8))
            await reopened.refresh(conversationId: "chat")
            XCTAssertEqual(reopened.statusLabel(for: service.worker), "Working")
        }
    }

    func testUncertainDecisionKeepsGroupAttentionAndDoesNotSubmitAgain() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = VoiceApprovalDecisionStore(directory: directory)
        let service = SubagentTestService()
        service.failDecision = true
        service.worker.currentRunId = "run"; service.worker.currentRunStatus = "running"
        service.worker.currentRunStatusDetail = "waiting_for_approval"
        service.recovery = try JSONDecoder().decode(RunRecoveryResponse.self,
            from: Data(#"{"runId":"run","conversationId":"child-chat","status":"running","latestSequence":4,"pendingApproval":{"approvalRequestId":"approval","checkpointId":"checkpoint","summary":"Review","status":"pending","createdAt":"","gatedToolCalls":[{"providerCallId":"generic-call","toolName":"calculator","summary":"Calculate the requested result"}]}}"#.utf8))
        let parent = try JSONDecoder().decode(RunDTO.self, from: Data(#"{"id":"parent","conversationId":"chat","status":"running"}"#.utf8))
        service.readActivities = { [SubagentActivity(parent: parent, workers: [service.worker])] }
        let review = VoiceTaskReview(runs: service, decisions: store)
        await review.refresh(runIds: ["run"], conversationId: "child-chat")
        await review.decide(runId: "run", approvalId: "approval", decision: .approving)
        review.clear()
        let groups = SubagentActivityModel(service: service, decisions: store)
        await groups.refresh(conversationId: "chat")
        XCTAssertEqual(groups.statusLabel(for: service.worker), "Needs approval")
        XCTAssertTrue(groups.needsAttention)
        let reopened = VoiceTaskReview(runs: service, decisions: store)
        await reopened.refresh(runIds: ["run"], conversationId: "child-chat")
        await reopened.decide(runId: "run", approvalId: "approval", decision: .approving)
        XCTAssertEqual(service.decisions, ["approving"])
        XCTAssertNil(reopened.items.first?.acknowledgment)
    }
}

@MainActor final class SubagentStateTests: ConfiguredServerTestCase {
    func testOverviewLoadingDistinguishesFailureAndEmptySuccessAndResets() async throws {
        let service = SubagentTestService()
        let model = SubagentActivityModel(service: service)
        XCTAssertFalse(model.loadedConversationIDs.contains("chat"))
        service.readActivities = { throw URLError(.notConnectedToInternet) }
        await model.refresh(conversationId: "chat")
        XCTAssertFalse(model.loadedConversationIDs.contains("chat"))
        XCTAssertNotNil(model.error)
        let (gate, continuation) = AsyncStream<Void>.makeStream()
        service.readActivities = {
            for await _ in gate { break }
            return []
        }
        let pending = Task { await model.refresh(conversationId: "chat") }
        await Task.yield()
        XCTAssertFalse(model.loadedConversationIDs.contains("chat"))
        continuation.yield(())
        continuation.finish()
        await pending.value
        XCTAssertTrue(model.loadedConversationIDs.contains("chat"))
        XCTAssertFalse(model.loadedConversationIDs.contains("another-chat"))
        XCTAssertTrue(model.activities.isEmpty)
        XCTAssertNil(model.error)
        model.reset()
        XCTAssertTrue(model.loadedConversationIDs.isEmpty)
    }

    func testActivityStartsLoadingAndOnlyBecomesEmptyAfterSuccessfulRead() async throws {
        let service = SubagentTestService()
        let model = SubagentWorkerModel(worker: service.worker, service: service, runs: reviewRuns())
        XCTAssertEqual(model.activityLoadState, .loading)
        let (gate, continuation) = AsyncStream<Void>.makeStream()
        service.beforeDetail = {
            for await _ in gate { break }
        }
        let pending = Task { await model.refresh() }
        await Task.yield()
        XCTAssertEqual(model.activityLoadState, .loading)
        XCTAssertTrue(model.messages.isEmpty)
        continuation.yield(())
        continuation.finish()
        await pending.value
        XCTAssertEqual(model.activityLoadState, .loaded)
        XCTAssertTrue(model.messages.isEmpty)
        model.stopObserving()
    }

    func testActivityFailureIsNotEmptyAndRetryRetainsLoadedMessages() async throws {
        let service = SubagentTestService()
        let model = SubagentWorkerModel(worker: service.worker, service: service, runs: reviewRuns())
        service.failDetail = true
        await model.refresh()
        XCTAssertEqual(model.activityLoadState, .failed)
        XCTAssertNotNil(model.error)
        service.failDetail = false
        service.messages = try JSONDecoder().decode([Message].self, from: Data(
            #"[{"id":"reply","role":"assistant","content":[{"type":"text","text":"Saved result"}]}]"#.utf8))
        await model.refresh()
        XCTAssertEqual(model.activityLoadState, .loaded)
        XCTAssertEqual(model.messages.count, 1)
        let (gate, continuation) = AsyncStream<Void>.makeStream()
        service.beforeDetail = {
            for await _ in gate { break }
        }
        let pending = Task { await model.refresh() }
        await Task.yield()
        XCTAssertEqual(model.activityLoadState, .loaded)
        XCTAssertEqual(model.messages.count, 1)
        service.failDetail = true
        continuation.yield(())
        continuation.finish()
        await pending.value
        XCTAssertEqual(model.activityLoadState, .loaded)
        XCTAssertEqual(model.messages.count, 1)
        XCTAssertNotNil(model.error)
        model.stopObserving()
    }

    func testOverviewRetainsKnownNameForLegacyRefreshOnlyInTheSameConversationAndScope() async throws {
        let service = SubagentTestService()
        service.authorizationGeneration = UUID()
        let parent = try JSONDecoder().decode(RunDTO.self,
            from: Data(#"{"id":"parent","conversationId":"chat","status":"running"}"#.utf8))
        service.worker.name = "Database reviewer"
        service.worker.task = "First task"
        service.readActivities = { [SubagentActivity(parent: parent, workers: [service.worker])] }
        service.readActivity = { _ in SubagentActivity(parent: parent, workers: [service.worker]) }
        let model = SubagentActivityModel(service: service)
        await model.refresh(conversationId: "chat")
        service.worker.name = nil
        service.worker.task = "A later task"
        await model.refresh(conversationId: "chat")
        XCTAssertEqual(model.workers.first?.title, "Database reviewer")
        XCTAssertEqual(model.workers.first?.taskSummary, "A later task")
        await model.refresh(conversationId: "chat", parentRunIds: [parent.id], preservingOtherParents: true)
        XCTAssertEqual(model.workers.first?.name, "Database reviewer")

        // A refreshed authorization must not inherit names even before its reset notification runs.
        service.authorizationGeneration = UUID()
        await model.refresh(conversationId: "chat")
        XCTAssertNil(model.workers.first?.name)
        model.reset() // The same reset fences account/conversation ownership changes.
        await model.refresh(conversationId: "chat")
        XCTAssertNil(model.workers.first?.name)
        XCTAssertEqual(model.workers.first?.title, "A later task")

        service.worker.name = "Other conversation reviewer"
        await model.refresh(conversationId: "chat")
        let foreign = try JSONDecoder().decode(RunDTO.self,
            from: Data(#"{"id":"foreign","conversationId":"other-chat","status":"running"}"#.utf8))
        service.worker.name = nil
        service.readActivities = { [SubagentActivity(parent: foreign, workers: [service.worker])] }
        await model.refresh(conversationId: "other-chat")
        XCTAssertNil(model.workers.first?.name)
    }

    func testNamedWorkerKeepsIdentityAcrossAssignmentsAndLegacyDetailWithoutReplacingContext() async throws {
        let service = SubagentTestService()
        service.worker.name = "Database reviewer"
        service.worker.task = "First task"
        service.worker.assignment = "The complete original assignment"
        let original = service.worker
        let model = SubagentWorkerModel(worker: original, service: service, runs: reviewRuns())
        service.worker.task = "A later task"
        service.worker.latestUpdate = "Later task completed"
        await model.refresh()
        XCTAssertEqual(model.worker.title, "Database reviewer")
        XCTAssertEqual(model.worker.taskSummary, "A later task")
        XCTAssertEqual(model.worker.id, original.id)
        XCTAssertEqual(model.worker.parentRunId, original.parentRunId)
        XCTAssertEqual(model.worker.conversationId, original.conversationId)
        XCTAssertEqual(model.fullAssignment, "The complete original assignment")
        service.worker.name = nil
        service.worker.assignment = nil
        await model.refresh()
        XCTAssertEqual(model.worker.name, "Database reviewer")
        XCTAssertEqual(model.fullAssignment, "The complete original assignment")
        service.failDetail = true
        await model.close()
        XCTAssertEqual(model.worker.name, "Database reviewer")
        XCTAssertEqual(model.worker.state, "closed")
        XCTAssertEqual(model.fullAssignment, "The complete original assignment")
        model.stopObserving()
    }

    func testRetainedWorkerDecodesOptionalConversationAndReportsWithoutChangingOrigin() throws {
        let data = Data(#"{"id":"child","parentRunId":"origin","rootRunId":"origin","conversationId":"private","state":"open","revision":1,"parentConversationId":"chat","reports":[{"id":"report","subagentId":"child","childRunId":"turn","parentRunId":"later","sequence":1,"message":"Source checked","createdAt":"2026-10-21T12:00:00Z"}]}"#.utf8)
        let worker = try JSONDecoder().decode(Subagent.self, from: data)
        XCTAssertEqual(worker.parentRunId, "origin")
        XCTAssertEqual(worker.parentConversationId, "chat")
        XCTAssertEqual(worker.reports?.first?.parentRunId, "later")
        let request = SubagentRunRequest(content: [RunContentItem(type: "text", text: "Continue")], parentRunId: "later")
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as! [String: Any]
        XCTAssertEqual(object["parentRunId"] as? String, "later")
    }
    func testNumericActivityTimestampDoesNotHidePendingWorkers() throws {
        let date = "2026-10-22T20:00:00.000Z"
        let milliseconds = try XCTUnwrap(RunStatusPresentation.timestamp(date)).timeIntervalSince1970 * 1_000
        let base: [String: Any] = ["id": "child", "parentRunId": "origin", "rootRunId": "origin",
            "conversationId": "private", "state": "open", "revision": 1,
            "currentRunId": "pending-child", "currentRunStatus": "running", "currentRunStatusDetail": "waiting_for_approval"]
        for timestamp: Any in [date, milliseconds, NSNull()] {
            var object = base
            object["lastActivityAt"] = timestamp
            let data = try JSONSerialization.data(withJSONObject: object)
            let worker = try JSONDecoder().decode(Subagent.self, from: data)
            XCTAssertEqual(worker.statusLabel, "Needs approval")
            XCTAssertEqual(worker.currentRunId, "pending-child")
            XCTAssertEqual(worker.lastActivityAt, timestamp is NSNull ? nil : date)
            XCTAssertEqual(try JSONDecoder().decode(Subagent.self, from: JSONEncoder().encode(worker)), worker)
        }
        var malformed = base
        malformed["lastActivityAt"] = ["invalid": true]
        XCTAssertThrowsError(try JSONDecoder().decode(Subagent.self, from: JSONSerialization.data(withJSONObject: malformed)))
        malformed = base
        malformed.removeValue(forKey: "id")
        XCTAssertThrowsError(try JSONDecoder().decode(Subagent.self, from: JSONSerialization.data(withJSONObject: malformed)))
    }

    func testRetainedWorkerDoesNotPresentHistoricalApprovalOrActivityAsCurrent() throws {
        var worker = Subagent(id: "child", parentRunId: "origin", rootRunId: "origin", conversationId: "private", state: "open", revision: 1)
        for status in ["running", "queued", "waiting_for_approval"] {
            worker.latestRunStatus = status
            worker.latestRunStatusDetail = "waiting_for_approval"
            XCTAssertEqual(worker.statusLabel, "Ready")
        }
    }

    func testRunEntryGroupsExactParentsAndScopesNavigationIdentity() async throws {
        let service = SubagentTestService()
        let model = SubagentActivityModel(service: service)
        let parent = try JSONDecoder().decode(RunDTO.self,
            from: Data(#"{"id":"parent","conversationId":"chat","status":"running","createdAt":"2026-10-21T12:00:00Z"}"#.utf8))
        let other = try JSONDecoder().decode(RunDTO.self,
            from: Data(#"{"id":"other","conversationId":"chat","status":"completed"}"#.utf8))
        let foreign = try JSONDecoder().decode(RunDTO.self,
            from: Data(#"{"id":"foreign","conversationId":"different-chat","status":"running"}"#.utf8))
        service.readActivities = {
            [SubagentActivity(parent: parent, workers: [service.worker]),
             SubagentActivity(parent: other, workers: [Subagent(id: "other-child", parentRunId: "other", rootRunId: "other", conversationId: "other-child-chat", state: "closed", revision: 1)]),
             SubagentActivity(parent: foreign, workers: [service.worker])]
        }
        await model.refresh(conversationId: "chat")
        let run = SubagentInspectionSelection(conversationId: "chat", parentRunId: "parent")
        let otherRun = SubagentInspectionSelection(conversationId: "chat", parentRunId: "other")
        XCTAssertEqual(run.groups(in: model.activities).map(\.id), ["parent"])
        XCTAssertEqual(run.groups(in: model.activities).first?.workers.map(\.id), [service.worker.id])
        XCTAssertEqual(otherRun.groups(in: model.activities).map(\.id), ["other"])
        let conversation = SubagentInspectionSelection(conversationId: "chat")
        XCTAssertEqual(Set(conversation.groups(in: model.activities).map(\.id)), ["parent", "other"])
        XCTAssertNotEqual(otherRun.id, run.id)
        XCTAssertNotEqual(run.id, SubagentInspectionSelection(conversationId: "different-chat", parentRunId: "parent").id)
        XCTAssertEqual(run.id, SubagentInspectionSelection(conversationId: "chat", parentRunId: "parent").id)
        XCTAssertEqual(model.activities[0].heading(parentTitle: "  Compare the release options  "), "Compare the release options")
        XCTAssertTrue(model.activities[0].heading(parentTitle: nil).hasPrefix("Task · "))
        XCTAssertEqual(model.activities[1].heading(parentTitle: " "), "Task")
    }

    func testConversationWorkerListDeduplicatesReuseWithoutLosingFreshStateOrRequestScope() throws {
        func parent(_ id: String, conversation: String = "chat") throws -> RunDTO {
            try JSONDecoder().decode(RunDTO.self, from: JSONSerialization.data(withJSONObject: [
                "id": id, "conversationId": conversation, "status": "completed"
            ]))
        }
        let old = Subagent(
            id: "retained", parentRunId: "first", rootRunId: "first", conversationId: "child",
            state: "open", revision: 1, latestUpdate: "Old result", lastActivityAt: "2026-10-22T10:00:00Z")
        var updated = Subagent(
            id: old.id, parentRunId: old.parentRunId, rootRunId: old.rootRunId, conversationId: old.conversationId,
            state: "closed", revision: 2, latestUpdate: "New result", lastActivityAt: "2026-10-22T11:00:00Z")
        let second = Subagent(
            id: "other", parentRunId: "second", rootRunId: "second", conversationId: "other-child",
            state: "open", revision: 1)
        let groups = [
            SubagentActivity(parent: try parent("first"), workers: [old, second]),
            SubagentActivity(parent: try parent("second"), workers: [updated]),
            SubagentActivity(parent: try parent("foreign", conversation: "another-chat"), workers: [
                Subagent(id: "foreign-worker", parentRunId: "foreign", rootRunId: "foreign", conversationId: "foreign-child", state: "open", revision: 1)
            ])
        ]
        let selection = SubagentInspectionSelection(conversationId: "chat")
        XCTAssertEqual(selection.workers(in: groups).map(\.id), ["retained", "other"])
        XCTAssertEqual(selection.workers(in: groups).first, updated)
        XCTAssertEqual(selection.workers(in: Array(groups.reversed())).first(where: { $0.id == old.id }), updated)
        XCTAssertEqual(SubagentInspectionSelection(conversationId: "chat", parentRunId: "first").workers(in: groups).first, updated)
        let previous = updated
        updated.latestUpdate = "Newest streamed update"
        updated.lastActivityAt = "2026-10-22T11:01:00.000Z"
        let equalRevision = [
            SubagentActivity(parent: try parent("first"), workers: [previous]),
            SubagentActivity(parent: try parent("second"), workers: [updated])
        ]
        XCTAssertEqual(selection.workers(in: equalRevision).first, updated)
        XCTAssertEqual(selection.workers(in: Array(equalRevision.reversed())).first, updated)
        var namedLegacy = old
        namedLegacy.name = "Database reviewer"
        let namedCopies = [
            SubagentActivity(parent: try parent("first"), workers: [namedLegacy]),
            SubagentActivity(parent: try parent("second"), workers: [updated])
        ]
        for copies in [namedCopies, Array(namedCopies.reversed())] {
            let retained = try XCTUnwrap(selection.workers(in: copies).first)
            XCTAssertEqual(retained.displayName, "Database reviewer")
            XCTAssertEqual(retained.latestUpdate, updated.latestUpdate)
            XCTAssertEqual(retained.revision, updated.revision)
        }
    }

    func testMessageFocusDiscoversFullOverviewAndRetainsAnOlderResponseOutsideTheRecentPage() async throws {
        let service = SubagentTestService()
        let model = SubagentActivityModel(service: service)
        let recent = try JSONDecoder().decode(RunDTO.self, from: Data(#"{"id":"recent","conversationId":"chat","status":"running"}"#.utf8))
        let older = try JSONDecoder().decode(RunDTO.self, from: Data(#"{"id":"older","conversationId":"chat","status":"completed"}"#.utf8))
        let other = Subagent(id: "other", parentRunId: "recent", rootRunId: "recent", conversationId: "other-child", state: "open", revision: 1)
        service.readActivities = { [SubagentActivity(parent: recent, workers: [other])] }
        service.readActivity = { _ in SubagentActivity(parent: older, workers: [service.worker]) }
        await model.refresh(conversationId: "chat", includingParentRunId: "older")
        let selection = SubagentInspectionSelection(conversationId: "chat", parentRunId: "older")
        XCTAssertEqual(selection.overviewWorkers(in: model.activities).map(\.id), ["other", service.worker.id])
        XCTAssertEqual(selection.workers(in: model.activities).map(\.id), [service.worker.id])
        service.readActivity = { _ in throw URLError(.notConnectedToInternet) }
        await model.refresh(conversationId: "chat", includingParentRunId: "older")
        XCTAssertEqual(selection.overviewWorkers(in: model.activities).count, 2)
        XCTAssertNotNil(model.error)
    }

    func testPausedWorkersRemainActiveAndRequestAttention() async throws {
        for detail in ["waiting_for_budget", "waiting_for_recovery"] {
            let service = SubagentTestService()
            let model = SubagentActivityModel(service: service)
            let parent = try JSONDecoder().decode(RunDTO.self,
                from: Data(#"{"id":"parent","conversationId":"chat","status":"completed"}"#.utf8))
            var worker = service.worker
            worker.currentRunId = "child-run"
            worker.currentRunStatus = "running"
            worker.currentRunStatusDetail = detail
            service.readActivities = { [SubagentActivity(parent: parent, workers: [worker])] }
            await model.refresh(conversationId: "chat")
            XCTAssertTrue(model.needsAttention, detail)
            XCTAssertEqual(SubagentActivitySummary(activities: model.activities).activeCount, 1, detail)
            XCTAssertEqual(SubagentActivitySummary(activities: model.activities).approvalCount, 0)
            worker.currentRunStatus = "completed"
            await model.refresh(conversationId: "chat")
            XCTAssertFalse(model.needsAttention)
            XCTAssertEqual(SubagentActivitySummary(activities: model.activities).activeCount, 0)
        }
    }

    func testRunInspectionCountsActiveAndApprovalWorkersWithoutCountingTerminalTurns() async throws {
        let service = SubagentTestService()
        let model = SubagentActivityModel(service: service)
        let parent = try JSONDecoder().decode(RunDTO.self,
            from: Data(#"{"id":"parent","conversationId":"chat","status":"completed"}"#.utf8))
        func worker(_ id: String, status: String, detail: String? = nil, state: String = "open") -> Subagent {
            var value = Subagent(id: id, parentRunId: "parent", rootRunId: "parent", conversationId: id + "-chat", state: state, revision: 1)
            value.currentRunId = "run-" + id; value.currentRunStatus = status; value.currentRunStatusDetail = detail
            return value
        }
        var workers = [worker("running", status: "running"), worker("queued", status: "queued"),
                       worker("approval", status: "running", detail: "waiting_for_approval"),
                       worker("done", status: "completed"), worker("failed", status: "failed"),
                       worker("cancelled", status: "cancelled"), worker("closed", status: "running", state: "closed"),
                       worker("closing", status: "running", state: "closing")]
        var admitted = service.worker
        admitted.latestRunId = "admitted"; admitted.latestRunStatus = "queued"
        workers.append(admitted)
        var latestRunning = worker("latest-running", status: "running")
        latestRunning.latestRunId = latestRunning.currentRunId; latestRunning.currentRunId = nil
        latestRunning.latestRunStatus = "running"
        workers.append(latestRunning)
        service.readActivities = { [SubagentActivity(parent: parent, workers: workers)] }
        await model.refresh(conversationId: "chat")
        XCTAssertEqual(SubagentActivitySummary(activities: model.activities).activeCount, 5)
        XCTAssertEqual(SubagentActivitySummary(activities: model.activities).approvalCount, 1)
        workers = [worker("running", status: "completed")]
        await model.refresh(conversationId: "chat")
        XCTAssertEqual(SubagentActivitySummary(activities: model.activities).activeCount, 0)
        XCTAssertEqual(SubagentActivitySummary(activities: model.activities).approvalCount, 0)
        model.reset()
        XCTAssertEqual(SubagentActivitySummary(activities: model.activities).activeCount, 0)
    }

    func testRunEntryRetainsWorkerPaneUntilConversationReset() async {
        let service = SubagentTestService()
        let model = SubagentActivityModel(service: service)
        XCTAssertEqual(model.page(workerId: "child"), "Chat")
        model.selectPage("Context", workerId: "child")
        model.selectPage("Runs", workerId: "other-child")
        await model.refresh(conversationId: "chat")
        XCTAssertEqual(model.page(workerId: "child"), "Context")
        XCTAssertEqual(model.page(workerId: "other-child"), "Runs")
        model.selectPage("invalid", workerId: "child")
        XCTAssertEqual(model.page(workerId: "child"), "Context")
        model.selectPage("Chat", workerId: "child")
        await model.refresh(conversationId: "chat")
        XCTAssertEqual(model.page(workerId: "child"), "Chat")
        XCTAssertEqual(model.page(workerId: "other-child"), "Runs")
        model.reset()
        XCTAssertEqual(model.page(workerId: "child"), "Chat")
        XCTAssertEqual(model.page(workerId: "other-child"), "Chat")
    }

    private func reviewRuns() -> RunsService {
        #if os(Linux)
        return RunsService(apiClient: APIClient(requestHandler: { _ in throw URLError(.notConnectedToInternet) }))
        #else
        return RunsService(apiClient: subagentTestClient())
        #endif
    }
    func testNewQueuedAssignmentBeforeCurrentRunAcquisitionRemainsQueued() {
        var worker = Subagent(id: "child", parentRunId: "origin", rootRunId: "origin", conversationId: "private", state: "open", revision: 1)
        worker.latestRunId = "new"; worker.latestRunStatus = "queued"
        XCTAssertEqual(worker.statusLabel, "Queued")
        worker.latestRunStatus = "running"; worker.latestRunStatusDetail = "queued_subagent"
        XCTAssertEqual(worker.statusLabel, "Queued")
    }
    func testReportsKeepChronologyWhenSequenceRestartsForAnotherChildRun() {
        let service = SubagentTestService()
        service.worker.reports = [
            SubagentProgressReport(id: "new", subagentId: "child", childRunId: "second", parentRunId: "later", sequence: 1, message: "Later", createdAt: "2026-10-21T11:00:00Z"),
            SubagentProgressReport(id: "old", subagentId: "child", childRunId: "first", parentRunId: "origin", sequence: 3, message: "Earlier", createdAt: "2026-10-21T10:00:00Z")
        ]
        let model = SubagentWorkerModel(worker: service.worker, service: service, runs: reviewRuns())
        XCTAssertEqual(model.progressReports.map(\.id), ["old", "new"])
        model.stopObserving()
    }
    func testFreshActiveParentCanAssignRetainedWorkerBeforeItHasWorkers() async {
        let service = SubagentTestService()
        var activeParent: String?
        let model = SubagentWorkerModel(worker: service.worker, service: service, runs: reviewRuns(), activeParentRunId: { activeParent })
        XCTAssertFalse(model.canFollowUp)
        activeParent = "fresh-parent"
        XCTAssertTrue(model.canFollowUp)
        model.draft = "Next assignment"
        await model.followUp()
        XCTAssertEqual(service.requestedParents.compactMap { $0 }, ["fresh-parent"])
        model.stopObserving()
    }

    func testLegacyPendingRecoveryUsesOriginalWireShapeWithoutActiveParent() async throws {
        let suite = "subagent-legacy-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SubagentOperationStore(defaults: defaults)
        try store.save(SubagentPendingOperation(key: "legacy-key", text: "Original"), workerId: "child")
        let service = SubagentTestService()
        let model = SubagentWorkerModel(worker: service.worker, service: service, runs: reviewRuns(), operations: store)
        XCTAssertFalse(model.canFollowUp)
        XCTAssertTrue(model.canRecoverFollowUp)
        await model.followUp()
        XCTAssertEqual(service.operationKeys, ["legacy-key"])
        XCTAssertEqual(service.requestedParents.count, 1)
        XCTAssertNil(service.requestedParents[0])
        XCTAssertNil(store.pending(workerId: "child"))
        model.stopObserving()
    }
    func testClosedParentRetiresPendingRequestButIdempotencyConflictRemainsRecoverable() async throws {
        for code in ["parent_run_closed", "subagent_parent_closed", "idempotency_conflict"] {
            let suite = "subagent-closed-" + UUID().uuidString
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = SubagentOperationStore(defaults: defaults)
            try store.save(SubagentPendingOperation(key: "old-key", text: "Original", parentRunId: "original-parent"), workerId: "child")
            let service = SubagentTestService()
            service.followUpError = NetworkError.apiError(statusCode: 409, message: "Rejected", code: code)
            let model = SubagentWorkerModel(worker: service.worker, service: service, runs: reviewRuns(), operations: store, activeParentRunId: { "new-parent" })
            await model.followUp()
            XCTAssertEqual(service.operationKeys, ["old-key"])
            XCTAssertEqual(service.requestedParents.compactMap { $0 }, ["original-parent"])
            XCTAssertEqual(store.pending(workerId: "child") != nil, code == "idempotency_conflict")
            XCTAssertEqual(model.canFollowUp, code != "idempotency_conflict")
            model.stopObserving()
        }
    }

    func testActiveParentDiscoversFirstWorkerAfterAnInitiallyEmptyPoll() async throws {
        let service = SubagentTestService()
        let model = SubagentActivityModel(service: service)
        let firstPoll = expectation(description: "Empty active-parent discovery completed")
        let secondPoll = expectation(description: "First worker discovered while parent remains active")
        let parent = try JSONDecoder().decode(RunDTO.self,
            from: Data(#"{"id":"parent","conversationId":"chat","status":"running"}"#.utf8))
        var reads = 0
        service.readActivities = {
            reads += 1
            return reads == 1 ? [] : [SubagentActivity(parent: parent, workers: [service.worker])]
        }
        let (ticks, continuation) = AsyncThrowingStream<Void, Error>.makeStream()
        var sleeps = 0
        let pending = Task {
            await model.observe(scope: SubagentDiscoveryScope(conversationId: "chat", activeRunId: "parent")) { interval in
                XCTAssertEqual(interval, 3_000_000_000)
                sleeps += 1
                if sleeps == 1 { firstPoll.fulfill() }
                if sleeps == 2 { secondPoll.fulfill() }
                var iterator = ticks.makeAsyncIterator()
                guard try await iterator.next() != nil else { throw CancellationError() }
            }
        }
        defer { continuation.finish(); pending.cancel() }
        await fulfillment(of: [firstPoll], timeout: 2)
        XCTAssertTrue(model.workers.isEmpty)
        continuation.yield(())
        await fulfillment(of: [secondPoll], timeout: 2)
        XCTAssertEqual(model.workers.map(\.id), [service.worker.id])
        XCTAssertEqual(model.activities.first?.parent.status, .running)
    }

    func testNewActiveRunChangesDiscoveryTaskIdentityWithoutChangingConversationScope() {
        let idle = SubagentDiscoveryScope(conversationId: "chat", activeRunId: nil)
        let active = SubagentDiscoveryScope(conversationId: "chat", activeRunId: "parent")
        XCTAssertNotEqual(idle, active)
        XCTAssertEqual(idle.conversationId, active.conversationId)
        XCTAssertEqual(idle.refreshNanoseconds, 15_000_000_000)
        XCTAssertEqual(active.refreshNanoseconds, 3_000_000_000)
    }

    func testCancelledDiscoveryTransportCannotPublishAnErrorIntoTheSameConversation() async throws {
        let service = SubagentTestService()
        let model = SubagentActivityModel(service: service)
        let parent = try JSONDecoder().decode(RunDTO.self,
            from: Data(#"{"id":"parent","conversationId":"chat","status":"running"}"#.utf8))
        service.readActivities = { [SubagentActivity(parent: parent, workers: [service.worker])] }
        await model.refresh(conversationId: "chat")
        let requested = expectation(description: "Old discovery request started")
        let completed = expectation(description: "Cancelled transport returned")
        let (responses, continuation) = AsyncStream<Void>.makeStream()
        service.readActivities = {
            requested.fulfill()
            var iterator = responses.makeAsyncIterator()
            _ = await iterator.next()
            throw URLError(.cancelled)
        }
        let pending = Task {
            await model.refresh(conversationId: "chat")
            completed.fulfill()
        }
        defer { continuation.finish(); pending.cancel() }
        await fulfillment(of: [requested], timeout: 2)
        pending.cancel()
        await fulfillment(of: [completed], timeout: 2)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.workers.map(\.id), [service.worker.id])
    }

    func testOverviewTakesPollingOwnershipAndRetainsOtherParentsUntilScopeReset() async throws {
        let service = SubagentTestService()
        let model = SubagentActivityModel(service: service)
        let parent = try JSONDecoder().decode(RunDTO.self,
            from: Data(#"{"id":"parent","conversationId":"chat","status":"running"}"#.utf8))
        let other = try JSONDecoder().decode(RunDTO.self,
            from: Data(#"{"id":"other","conversationId":"chat","status":"completed"}"#.utf8))
        service.readActivities = { [SubagentActivity(parent: parent, workers: []), SubagentActivity(parent: other, workers: [])] }
        let idleStarted = expectation(description: "Chat idle wait started")
        let idleStopped = expectation(description: "Prior chat observer completed")
        let (idleTicks, idleContinuation) = AsyncThrowingStream<Void, Error>.makeStream()
        let idle = Task {
            await model.observe(scope: SubagentDiscoveryScope(conversationId: "chat", activeRunId: nil)) { interval in
                XCTAssertEqual(interval, 15_000_000_000)
                idleStarted.fulfill()
                var iterator = idleTicks.makeAsyncIterator()
                guard try await iterator.next() != nil else { throw CancellationError() }
            }
            idleStopped.fulfill()
        }
        await fulfillment(of: [idleStarted], timeout: 2)
        var reads = 0
        service.readActivity = { id in
            XCTAssertEqual(id, "parent")
            reads += 1
            return SubagentActivity(parent: parent, workers: reads == 1 ? [] : [service.worker])
        }
        let overviewStarted = expectation(description: "Overview owns the active wait")
        let discovered = expectation(description: "Overview discovers the arriving worker")
        let continued = expectation(description: "Late cancelled caller leaves the overview polling")
        let overviewStopped = expectation(description: "Reset cancels the current overview owner")
        let (ticks, continuation) = AsyncThrowingStream<Void, Error>.makeStream()
        var sleeps = 0
        let overview = Task {
            await model.observe(scope: SubagentDiscoveryScope(conversationId: "chat", activeRunId: "parent"), parentRunId: "parent") { interval in
                XCTAssertEqual(interval, 3_000_000_000)
                sleeps += 1
                if sleeps == 1 { overviewStarted.fulfill() }
                if sleeps == 2 { discovered.fulfill() }
                if sleeps == 3 { continued.fulfill() }
                var iterator = ticks.makeAsyncIterator()
                guard try await iterator.next() != nil else { throw CancellationError() }
            }
            overviewStopped.fulfill()
        }
        defer { idleContinuation.finish(); continuation.finish(); idle.cancel(); overview.cancel() }
        await fulfillment(of: [idleStopped, overviewStarted], timeout: 2)
        continuation.yield(())
        await fulfillment(of: [discovered], timeout: 2)
        XCTAssertEqual(model.workers.map(\.id), [service.worker.id])
        XCTAssertEqual(Set(model.activities.map(\.id)), ["parent", "other"])
        XCTAssertNil(model.error)
        let staleCompleted = expectation(description: "Already cancelled observer caller returned")
        let (entry, entryContinuation) = AsyncStream<Void>.makeStream()
        let stale = Task {
            var iterator = entry.makeAsyncIterator()
            _ = await iterator.next()
            await model.observe(scope: SubagentDiscoveryScope(conversationId: "chat", activeRunId: nil)) { _ in
                XCTFail("An already cancelled caller must not acquire observation ownership")
            }
            staleCompleted.fulfill()
        }
        defer { entryContinuation.finish(); stale.cancel() }
        stale.cancel()
        await fulfillment(of: [staleCompleted], timeout: 2)
        continuation.yield(())
        await fulfillment(of: [continued], timeout: 2)
        model.reset()
        await fulfillment(of: [overviewStopped], timeout: 2)
        XCTAssertTrue(model.activities.isEmpty)
    }

    func testChildInspectionKeepsTheInlineCallOwnerUntilActualChatDeparture() {
        XCTAssertTrue(ChatInspectionNavigation.preservesCall(liveDetails: false, subagentParent: "accepted-parent"))
        XCTAssertTrue(ChatInspectionNavigation.preservesCall(liveDetails: true, subagentParent: nil))
        XCTAssertFalse(ChatInspectionNavigation.preservesCall(liveDetails: false, subagentParent: nil))
    }
    func testCanonicalAssignmentSurvivesQueuedClosedWorkerWithoutTranscriptAndLaterOverview() async {
        let service = SubagentTestService()
        let assignment = String(repeating: "Queued original instruction. ", count: 60)
        service.worker.assignment = assignment
        service.worker.task = "Bounded preview"
        let api = subagentTestClient()
        let model = SubagentWorkerModel(worker: service.worker, service: service, runs: RunsService(apiClient: api), activeParentRunId: { "parent" })
        XCTAssertEqual(model.fullAssignment, assignment)
        await model.refresh()
        service.worker.assignment = nil
        await model.refresh()
        XCTAssertEqual(model.fullAssignment, assignment)
        await model.close()
        XCTAssertEqual(model.worker.state, "closed")
        XCTAssertEqual(model.fullAssignment, assignment)
        XCTAssertTrue(model.messages.isEmpty)
        model.stopObserving()
    }
    func testCompactPreviewFormatsNativeInlineMarkdownWithoutInteractiveLinks() {
        let value = SubagentPreview.formatted("**Done**: `file.json` [report](https://example.invalid/report)\nNext _step_")
        XCTAssertEqual(String(value.characters), "Done: file.json report\nNext step")
        XCTAssertTrue(value.runs.allSatisfy { $0.link == nil })
        XCTAssertTrue(value.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
        XCTAssertTrue(value.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })
    }
    func testCompactPreviewPreservesWhitespaceAndUnfinishedMarkdown() {
        let value = SubagentPreview.formatted("First line\n  Second line\n**unfinished")
        XCTAssertEqual(String(value.characters), "First line\n  Second line\n**unfinished")
    }
    func testFullAssignmentUsesAllTextBlocksOfTheEarliestCanonicalUserMessage() async throws {
        let service = SubagentTestService()
        service.worker.task = "Bounded preview"
        let firstBlock = String(repeating: "Original assignment paragraph. ", count: 40)
        let payload: [[String: Any]] = [
            ["id": "followup", "sequence": 30, "role": "user", "content": "Later instruction"],
            ["id": "assistant", "sequence": 1, "role": "assistant", "content": "Not the assignment"],
            ["id": "initial", "sequence": 2, "role": "user", "content": [
                ["type": "text", "text": firstBlock],
                ["type": "image", "url": "https://example.invalid/attachment"],
                ["type": "reasoning_text", "text": "Not user-visible assignment text"],
                ["type": "text", "text": "Second assignment paragraph"]
            ]]
        ]
        service.messages = try JSONDecoder().decode([Message].self, from: JSONSerialization.data(withJSONObject: payload))
        let api = subagentTestClient()
        let model = SubagentWorkerModel(worker: service.worker, service: service, runs: RunsService(apiClient: api), activeParentRunId: { "parent" })
        XCTAssertEqual(model.fullAssignment, "Bounded preview")
        await model.refresh()
        XCTAssertEqual(model.fullAssignment, firstBlock + "\n\nSecond assignment paragraph")
        model.stopObserving()
    }
    func testFullAssignmentFallsBackToTaskWhenCanonicalUserTextIsUnavailable() async throws {
        let service = SubagentTestService()
        service.worker.name = "Database reviewer"
        service.worker.task = "Bounded preview"
        service.messages = try JSONDecoder().decode([Message].self,
            from: Data(#"[{"id":"empty","role":"user","content":[{"type":"text","text":"  "},{"type":"image","url":"https://example.invalid/image"}]},{"id":"assistant","role":"assistant","content":"Assistant result"}]"#.utf8))
        let api = subagentTestClient()
        let model = SubagentWorkerModel(worker: service.worker, service: service, runs: RunsService(apiClient: api), activeParentRunId: { "parent" })
        await model.refresh()
        XCTAssertEqual(model.fullAssignment, "Bounded preview")
        model.stopObserving()
    }
    func testInspectorUsesFreshRunRecoveryInsteadOfAnOlderWorkerApproval() async throws {
        let service = SubagentTestService()
        service.worker.currentRunId = "run"
        service.worker.currentRunStatus = "running"
        service.worker.currentRunStatusDetail = "waiting_for_approval"
        service.recovery = try JSONDecoder().decode(RunRecoveryResponse.self,
            from: Data(#"{"runId":"run","conversationId":"child-chat","status":"completed","latestSequence":5}"#.utf8))
        let model = SubagentWorkerModel(worker: service.worker, service: service, runs: RunsService(apiClient: subagentTestClient()))
        await model.refresh()
        XCTAssertEqual(model.statusLabel, "Completed")
        XCTAssertEqual(model.worker.statusLabel, "Needs approval")
        model.stopObserving()
    }
    func testLostFollowUpRetainsKeyAcrossInspectorRecreationAndAcknowledgedRunSurvivesReadFailure() async throws {
        let suite = "subagents-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SubagentOperationStore(defaults: defaults)
        let service = SubagentTestService()
        service.failFollowUp = true
        let api = subagentTestClient()
        let runs = RunsService(apiClient: api)
        let first = SubagentWorkerModel(worker: service.worker, service: service, runs: runs, operations: store, activeParentRunId: { "parent" })
        first.draft = "Continue checking"
        await first.followUp()
        XCTAssertNotNil(store.pending(workerId: "child"))
        first.stopObserving()
        let reopened = SubagentWorkerModel(worker: service.worker, service: service, runs: runs, operations: store, activeParentRunId: { "parent" })
        XCTAssertEqual(reopened.draft, "Continue checking")
        service.failFollowUp = false
        service.failDetail = true
        await reopened.followUp()
        XCTAssertEqual(service.operationKeys.count, 2)
        XCTAssertEqual(service.operationKeys[0], service.operationKeys[1])
        XCTAssertNil(store.pending(workerId: "child"))
        XCTAssertEqual(reopened.runs.first?.id, "followup")
        XCTAssertTrue(reopened.needsRecovery)
        XCTAssertFalse(reopened.canFollowUp)
        reopened.stopObserving()
    }
    func testAnOlderFollowUpAcknowledgementCannotClearANewerPendingInstruction() throws {
        let suite = "subagents-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SubagentOperationStore(defaults: defaults)
        let current = SubagentPendingOperation(key: "new-key", text: "New instruction")
        try store.save(current, workerId: "child")
        store.clear(workerId: "child", matchingKey: "old-key")
        XCTAssertEqual(store.pending(workerId: "child"), current)
        store.clear(workerId: "child", matchingKey: "new-key")
        XCTAssertNil(store.pending(workerId: "child"))
    }
    func testDefinitiveInstructionRejectionShowsTheServerReasonAndAllowsANewOperation() async {
        let suite = "subagents-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = SubagentTestService()
        service.followUpError = NetworkError.apiError(statusCode: 403, message: "Delegation budget exhausted", code: "budget_exceeded")
        let api = subagentTestClient()
        let store = SubagentOperationStore(defaults: defaults)
        let model = SubagentWorkerModel(worker: service.worker, service: service, runs: RunsService(apiClient: api), operations: store, activeParentRunId: { "parent" })
        model.draft = "Continue"
        await model.followUp()
        XCTAssertNil(store.pending(workerId: "child"))
        XCTAssertTrue(model.error?.contains("Delegation budget exhausted") == true)
        XCTAssertTrue(model.canFollowUp)
        model.stopObserving()
    }
    func testCanonicalCloseAcknowledgementSurvivesFailedRefresh() async {
        let service = SubagentTestService()
        service.failDetail = true
        let api = subagentTestClient()
        let model = SubagentWorkerModel(worker: service.worker, service: service, runs: RunsService(apiClient: api), activeParentRunId: { "parent" })
        await model.close()
        XCTAssertEqual(model.worker.state, "closed")
        XCTAssertFalse(model.canClose)
        XCTAssertFalse(model.canFollowUp)
        model.stopObserving()
    }
    func testStopRechecksTheDisplayedTurnBeforeCancelling() async {
        let service = SubagentTestService()
        var original = service.worker
        original.currentRunId = "displayed"
        var changed = original
        changed.currentRunId = "replacement"
        service.worker = changed
        let api = subagentTestClient()
        let model = SubagentWorkerModel(worker: original, service: service, runs: RunsService(apiClient: api), activeParentRunId: { "parent" })
        await model.stop()
        XCTAssertEqual(model.worker.currentRunId, "replacement")
        XCTAssertTrue(model.error?.contains("Current work changed") == true)
        model.stopObserving()
    }
    func testLateParentDiscoveryCannotRestoreResetScope() async throws {
        let service = SubagentTestService()
        let model = SubagentActivityModel(service: service)
        let requested = expectation(description: "Parent discovery started before reset")
        let completed = expectation(description: "Late parent discovery completed")
        let (responses, continuation) = AsyncThrowingStream<[SubagentActivity], Error>.makeStream()
        service.readActivities = {
            requested.fulfill()
            var iterator = responses.makeAsyncIterator()
            guard let response = try await iterator.next() else { throw CancellationError() }
            return response
        }
        let pending = Task {
            await model.refresh(conversationId: "chat")
            completed.fulfill()
        }
        // A single yield does not guarantee the request has installed its response waiter.
        // Finish/cancel also releases that waiter if either bounded expectation fails.
        defer { continuation.finish(); pending.cancel() }
        await fulfillment(of: [requested], timeout: 2)
        model.reset()
        let parent = try JSONDecoder().decode(RunDTO.self, from: Data(#"{"id":"parent","conversationId":"chat","status":"completed"}"#.utf8))
        continuation.yield([SubagentActivity(parent: parent, workers: [service.worker])])
        continuation.finish()
        await fulfillment(of: [completed], timeout: 2)
        XCTAssertTrue(model.activities.isEmpty)
    }
    func testUnknownInheritanceBlocksEditingAndSuccessfulRetryKeepsNilOverride() async throws {
        let policy = SubagentPolicyFixture()
        policy.failAssistant = true
        let model = ChatSettingsViewModel(conversations: policy, assistants: policy, chatId: policy.chat.id, loadImmediately: false)
        await model.reload()
        XCTAssertFalse(model.canEditDelegation)
        XCTAssertFalse(model.delegationResolved)
        XCTAssertNotNil(model.errorMessage)
        policy.failAssistant = false
        await model.reload()
        XCTAssertTrue(model.canEditDelegation)
        XCTAssertTrue(model.effectiveDelegationEnabled)
        XCTAssertNil(model.delegation)
    }
    func testExplicitOverrideCanReturnToAssistantInheritanceAfterReopeningSettings() async {
        let policy = SubagentPolicyFixture()
        policy.chat = Chat(id: policy.chat.id, title: "Chat", model: "model", assistantId: "assistant",
            delegation: DelegationSettings(enabled: false))
        policy.failAssistant = true
        let model = ChatSettingsViewModel(conversations: policy, assistants: policy,
            chatId: policy.chat.id, loadImmediately: false)
        await model.reload()
        XCTAssertTrue(model.canEditDelegation)
        XCTAssertFalse(model.effectiveDelegationEnabled)
        XCTAssertNil(model.assistant)
        XCTAssertEqual(model.assistantId, "assistant", "The reset action must remain available without a cached assistant")

        policy.failAssistant = false
        await model.saveDelegation(nil)
        XCTAssertNil(model.delegation)
        XCTAssertTrue(model.effectiveDelegationEnabled)
        XCTAssertEqual(model.assistant?.id, "assistant")
    }

    func testWorkUpdatesRequireSupportAndMemoryAndVerifyUncertainWrite() async {
        let policy = SubagentPolicyFixture()
        let model = ChatSettingsViewModel(conversations: policy, assistants: policy, chatId: "quiet", loadImmediately: false)
        for fresh in [nil, true, false] as [Bool?] {
            policy.chat = Chat(id: "quiet", title: "Chat", model: "model", fresh: fresh,
                               workUpdates: fresh == false ? nil : .inherit)
            await model.reload()
            await model.saveWorkUpdates(.onRequest)
            XCTAssertEqual(policy.workWrites, 0)
        }
        policy.chat = Chat(id: "quiet", title: "Chat", model: "model", fresh: false, workUpdates: .inherit)
        policy.throwAfterWrite = true
        await model.reload()
        await model.saveWorkUpdates(.onRequest)
        XCTAssertEqual(policy.workWrites, 1)
        XCTAssertEqual(model.workUpdates, .onRequest)
        XCTAssertEqual(model.fresh, false)
        XCTAssertNil(model.freshError)
        policy.failChat = true
        await model.saveWorkUpdates(.inherit)
        XCTAssertEqual(policy.workWrites, 2)
        XCTAssertNil(model.workUpdates)
        XCTAssertNotNil(model.freshError)
    }

    func testFreshWriteReloadsServerStateAndKeepsFailureVisible() async {
        let policy = SubagentPolicyFixture()
        policy.chat = Chat(id: "fresh", title: "Chat", model: "model", fresh: false)
        let model = ChatSettingsViewModel(conversations: policy, assistants: policy, chatId: "fresh", loadImmediately: false)
        await model.reload()
        policy.failFreshWrite = true
        await model.saveFresh(true)
        XCTAssertEqual(model.fresh, false)
        XCTAssertNotNil(model.freshError)
        policy.failFreshWrite = false
        await model.saveFresh(true)
        XCTAssertEqual(model.fresh, true)
        XCTAssertNil(model.freshError)
        policy.failChat = true
        await model.saveFresh(false)
        XCTAssertNil(model.fresh)
        XCTAssertNotNil(model.freshError)
    }

    func testSavedChatReportsWhenServerDroppedTeamSelection() async {
        let policy = SubagentPolicyFixture()
        let model = ChatSettingsViewModel(conversations: policy, assistants: policy, chatId: policy.chat.id, loadImmediately: false)
        let team = DelegationSettings(enabled: true, mode: "team", teamId: "quality")
        await model.reload()
        policy.legacyDelegation = true
        await model.saveDelegation(team)
        XCTAssertEqual(model.delegation, DelegationSettings(enabled: true))
        XCTAssertNotNil(model.errorMessage)
        policy.legacyDelegation = false
        await model.saveDelegation(team)
        XCTAssertEqual(model.delegation, team)
        XCTAssertNil(model.errorMessage)
    }

    func testUncertainPolicyWriteRecoversCanonicalValueRatherThanRollingBack() async {
        let policy = SubagentPolicyFixture()
        policy.throwAfterWrite = true
        let model = ChatSettingsViewModel(conversations: policy, assistants: policy, chatId: policy.chat.id, loadImmediately: false)
        await model.reload()
        await model.saveDelegation(DelegationSettings(enabled: false))
        XCTAssertFalse(model.effectiveDelegationEnabled)
        XCTAssertFalse(DelegationWriteState.isPending(chatId: policy.chat.id))
        XCTAssertTrue(model.delegationResolved)
        XCTAssertNotNil(model.errorMessage)
    }
    func testUnreconciledPolicyWriteStaysBlockedUntilAuthoritativeRetry() async {
        let policy = SubagentPolicyFixture()
        let model = ChatSettingsViewModel(conversations: policy, assistants: policy, chatId: policy.chat.id, loadImmediately: false)
        await model.reload()
        policy.failReadAfterWrite = true
        await model.saveDelegation(DelegationSettings(enabled: false))
        XCTAssertFalse(model.canEditDelegation)
        XCTAssertTrue(DelegationWriteState.isPending(chatId: policy.chat.id))
        policy.failChat = false
        await model.reload()
        XCTAssertFalse(model.effectiveDelegationEnabled)
        XCTAssertFalse(DelegationWriteState.isPending(chatId: policy.chat.id))
    }
    func testTerminalStatusOverridesOldApprovalWhileNewRunStatusStaysPaired() throws {
        var worker = try JSONDecoder().decode(Subagent.self, from: subagentData())
        worker.latestRunStatus = "completed"
        worker.latestRunStatusDetail = "waiting_for_approval"
        XCTAssertEqual(worker.statusLabel, "Completed")
        worker.currentRunId = "new"
        worker.currentRunStatus = "running"
        worker.currentRunStatusDetail = "streaming"
        XCTAssertEqual(worker.statusLabel, "Working")
        worker.currentRunStatus = "failed"
        XCTAssertEqual(worker.statusLabel, "Needs attention")
        var item = MessageContentItem(type: "tool_invocation", text: nil, url: nil, status: "requires_approval")
        item.terminalRunStatus = .cancelled
        XCTAssertEqual(item.toolStatusLabel, "Approval no longer active")
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as! [String: Any]
        XCTAssertNil(object["terminalRunStatus"])
    }
}

private final class SubagentPolicyFixture: ConversationPolicyServing, AssistantPolicyServing {
    var chat = Chat(id: UUID().uuidString, title: "Chat", model: "model", assistantId: "assistant")
    var failAssistant = false
    var failChat = false
    var throwAfterWrite = false
    var failReadAfterWrite = false
    func fetchChat(chatId _: String) async throws -> Chat {
        if failChat { throw URLError(.notConnectedToInternet) }
        return chat
    }
    func getAssistant(id: String) async throws -> Assistant {
        if failAssistant { throw URLError(.notConnectedToInternet) }
        return Assistant(id: id, name: "Assistant", description: "", model: "model", instructions: "", instructionsId: nil,
            createdAt: "", externalId: nil, createdBy: "owner", tools: nil, delegation: DelegationSettings(enabled: true))
    }
    var workWrites = 0
    func updateWorkUpdates(chatId: String, workUpdates: WorkUpdates) async throws {
        workWrites += 1
        chat = Chat(id: chatId, title: "Chat", model: "model", fresh: chat.fresh, workUpdates: workUpdates)
        if throwAfterWrite { throw URLError(.networkConnectionLost) }
    }
    var failFreshWrite = false
    func updateFresh(chatId: String, fresh: Bool) async throws {
        if failFreshWrite { throw URLError(.networkConnectionLost) }
        chat = Chat(id: chatId, title: "Chat", model: "model", fresh: fresh)
    }
    var legacyDelegation = false
    func updateDelegation(chatId: String, delegation: DelegationSettings?) async throws {
        let saved = legacyDelegation ? delegation.map { DelegationSettings(enabled: $0.enabled) } : delegation
        chat = Chat(id: chatId, title: "Chat", model: "model", assistantId: "assistant", delegation: saved)
        if failReadAfterWrite { failChat = true }
        if throwAfterWrite { throw URLError(.networkConnectionLost) }
    }
}

private final class SubagentTestService: SubagentServing, VoiceRunReviewServing {
    var authorizationGeneration: UUID? = nil
    func approvalDecisionScope() async throws -> VoiceApprovalDecisionScope { throw VoiceProtocolError.incompatible }
    var worker = Subagent(id: "child", parentRunId: "parent", rootRunId: "parent", conversationId: "child-chat", state: "open", revision: 1)
    var failFollowUp = false
    var followUpError: Error?
    var failDetail = false
    var operationKeys: [String] = []
    var requestedParents: [String?] = []
    var messages: [Message] = []
    var recovery: RunRecoveryResponse?
    var decisions: [String] = []
    var failDecision = false
    func approvalRecovery(runId: String) async throws -> RunRecoveryResponse { try await getRunRecovery(runId) }
    func getRunRecovery(_: String) async throws -> RunRecoveryResponse {
        guard let recovery else { throw URLError(.notConnectedToInternet) }
        return recovery
    }
    func getRunResult(_: String) async throws -> RunResultResponse { throw URLError(.notConnectedToInternet) }
    func approveRunApproval(_: String, approvalRequestId _: String) async throws {
        decisions.append("approving"); if failDecision { throw VoiceProtocolError.uncertainCommand }
    }
    func rejectRunApproval(_: String, approvalRequestId _: String) async throws {
        decisions.append("rejecting"); if failDecision { throw VoiceProtocolError.uncertainCommand }
    }
    func cancelRun(_: String) async throws { /* The fake has no running task to cancel. */ }
    var readActivities: (() async throws -> [SubagentActivity])?
    var readActivity: ((String) async throws -> SubagentActivity)?
    func listActivities(conversationId _: String) async throws -> [SubagentActivity] { try await readActivities?() ?? [] }
    func activity(conversationId _: String, parentRunId: String) async throws -> SubagentActivity {
        if let readActivity { return try await readActivity(parentRunId) }
        throw URLError(.notConnectedToInternet)
    }
    var beforeDetail: (() async throws -> Void)?
    func detail(id _: String) async throws -> SubagentDetail {
        try await beforeDetail?()
        if failDetail { throw URLError(.notConnectedToInternet) }
        return SubagentDetail(worker: worker, runs: [], messages: messages, recovery: recovery)
    }
    func followUp(id _: String, text _: String, operationKey: String) async throws -> RunDTO {
        requestedParents.append(nil)
        return try result(operationKey: operationKey)
    }
    func followUpForParent(id _: String, text _: String, operationKey: String, parentRunId: String) async throws -> RunDTO {
        requestedParents.append(parentRunId)
        return try result(operationKey: operationKey)
    }
    private func result(operationKey: String) throws -> RunDTO {
        operationKeys.append(operationKey)
        if let followUpError { throw followUpError }
        if failFollowUp { throw URLError(.networkConnectionLost) }
        return try JSONDecoder().decode(RunDTO.self, from: runData(id: "followup"))
    }
    func close(id _: String) async throws -> Subagent {
        Subagent(id: "child", parentRunId: "parent", rootRunId: "parent", conversationId: "child-chat", state: "closed", revision: 2)
    }
}
private func subagentData(state: String = "open") -> Data {
    Data("{\"id\":\"child\",\"parentRunId\":\"parent\",\"rootRunId\":\"parent\",\"conversationId\":\"child-chat\",\"state\":\"\(state)\",\"revision\":1}".utf8)
}
private func runData(id: String) -> Data {
    Data("{\"id\":\"\(id)\",\"conversationId\":\"child-chat\",\"subagentId\":\"child\",\"parentRunId\":\"parent\",\"rootRunId\":\"parent\",\"status\":\"queued\"}".utf8)
}
private func subagentTestClient() -> APIClient {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [SubagentTestURLProtocol.self]
    return APIClient(session: URLSession(configuration: config),
        configuration: APIClientConfiguration(baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: "test"))
}
private final class SubagentTestURLProtocol: URLProtocol, @unchecked Sendable {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, data) = try Self.handler?(request) ?? (200, Data(#"{"runId":"replacement","conversationId":"child-chat","status":"running","latestSequence":1}"#.utf8))
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
}

#if canImport(UIKit)
import SwiftUI

@MainActor
final class SubagentLayoutTests: XCTestCase {
    func testLongWorkerAndReportRowsAtCompactWideAndAccessibleSizes() throws {
        let worker = Subagent(
            id: "worker-layout", parentRunId: "parent-layout", rootRunId: "parent-layout",
            conversationId: "child-layout", state: "open", revision: 1,
            name: String(repeating: "Database reviewer ", count: 4).trimmingCharacters(in: .whitespaces),
            model: "azure/gpt-6.1-sol-with-a-long-deployment-name",
            task: "Review the task and retain the original assignment across several follow-up requests",
            latestUpdate: "The first part is complete. I am checking the remaining details before reporting back.",
            createdAt: "2026-10-22T19:00:00Z"
        )
        let report = SubagentProgressReport(
            id: "report-layout", subagentId: worker.id, childRunId: "child-run-layout",
            parentRunId: worker.parentRunId, sequence: 1,
            message: "The assignment has been checked and the result is ready for the parent task.",
            createdAt: "2026-10-22T19:01:00Z"
        )
        for (name, width, size, scheme) in [
            ("compact-dark", 320.0, DynamicTypeSize.large, ColorScheme.dark),
            ("wide-light", 760.0, .large, .light),
            ("compact-accessibility", 320.0, .accessibility3, .dark)
        ] {
            let run = try JSONDecoder().decode(RunDTO.self, from: Data(
                #"{"id":"run-layout","conversationId":"child-layout","status":"completed","createdAt":"2026-10-22T19:01:00Z"}"#.utf8))
            let runRow = SubagentRunHeader(run: run, number: 3)
                .padding(20)
                .frame(width: width)
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, scheme)
            let runRenderer = ImageRenderer(content: runRow)
            let runImage = try XCTUnwrap(runRenderer.uiImage)
            XCTAssertLessThan(runImage.size.height, size.isAccessibilitySize ? 600 : 200,
                              "A run header should size to its content instead of expanding vertically")
            let runAttachment = XCTAttachment(image: runImage)
            runAttachment.name = "Subagent-run-" + name
            runAttachment.lifetime = .keepAlways
            add(runAttachment)
            let content = VStack(alignment: .leading, spacing: 24) {
                SubagentSummaryRow(worker: worker, status: "Confirming decision", expanded: true, showsAssignment: true)
                Divider()
                SubagentProgressReportRow(report: report)
                Divider()
                SubagentIdentityRow(title: "Original parent Run", value: "1016473f-477b-4ab7-901c-cb3a982d31c9")
            }
            .padding(20)
            .frame(width: width, alignment: .leading)
            .background(Color(uiColor: .systemBackground))
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage)
            XCTAssertEqual(image.size.width, width, accuracy: 1)
            let attachment = XCTAttachment(image: image)
            attachment.name = "Subagent-rows-" + name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
#endif
