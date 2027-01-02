import Foundation
import GaiaSDK
import XCTest
@testable import GaiaCodeReview

final class SessionGroupsTests: XCTestCase {
    private func state() throws -> CodeProjects {
        try JSONDecoder().decode(CodeProjects.self, from: Data("""
        {"version":4,"projects":[
            {"id":"app","name":"Calendar","pinned":false},
            {"id":"web","name":"Website","pinned":true}
        ],"items":[
            {"sessionId":"older","projectId":"app","pinned":true},
            {"sessionId":"archived","projectId":"app","pinned":true,"archivedVersion":2},
            {"sessionId":"newer","projectId":"app","pinned":true,"archivedVersion":1},
            {"sessionId":"live","projectId":"app","pinned":false,"archivedVersion":2},
            {"sessionId":"other","projectId":"web","pinned":false}
        ]}
        """.utf8))
    }

    private func task(_ id: String, state: String = "review", parent: String? = nil) throws -> CodeSession {
        try JSONDecoder().decode(CodeSession.self, from: Data("""
        {"id":"\(id)","title":"Example","repository":"Calendar","branch":"main","host":"QA",
         "model":"fixture","parentTaskId":\(parent.map { "\"\($0)\"" } ?? "null"),
         "state":"\(state)","version":2,"updatedAt":"2026-01-01T00:00:00Z"}
        """.utf8))
    }

    func testDelegatedSessionsGroupOnlyUnderVisibleParentsAndRemainSearchable() throws {
        let items = try [task("parent"), task("child", parent: "parent"),
                         task("blocked", state: "blocked", parent: "parent"), task("orphan", parent: "missing")]
        let grouped = SessionGroups(items: items, state: nil, archive: true, showProjects: false, mode: .sidebar(search: ""))
        XCTAssertEqual(grouped.recent.map(\.id), ["parent", "blocked", "orphan"])
        XCTAssertEqual(grouped.repositoryCounts["parent"], 3)
        let found = SessionGroups(items: items, state: nil, archive: true, showProjects: false, mode: .sidebar(search: "#child"))
        XCTAssertEqual(found.recent.map(\.id), ["child"])
    }

    func testProjectsKeepSessionOrderAndExcludeOnlyCurrentInactiveArchives() throws {
        let list = try [task("newer"), task("archived"), task("live", state: "running"),
                        task("other"), task("older"), task("unassigned")]
        let organization = try state()
        let groups = SessionGroups(items: list, state: organization, archive: true, showProjects: true)
        XCTAssertEqual(organization.unarchivedSessions(in: list).map(\.id),
                       ["newer", "live", "other", "older", "unassigned"])
        XCTAssertEqual(groups.archived.map(\.id), ["archived"])
        XCTAssertEqual(groups.pinned.map(\.id), ["newer", "older"])
        XCTAssertEqual(groups.recent.map(\.id), ["live", "other", "unassigned"])
        XCTAssertEqual(groups.children["app"]?.map(\.id), ["newer", "live", "older"])
        XCTAssertEqual(groups.children["web"]?.map(\.id), ["other"])
    }

    func testFailedChecksAndFailedTasksStayVisibleWhileOldApprovalsDoNotDemandAction() throws {
        func child(_ state: String, _ details: String) throws -> CodeSession {
            try JSONDecoder().decode(CodeSession.self, from: Data("""
            {"id":"\(state)","title":"Fix","repository":"Calendar","branch":"main","host":"QA",
             "model":"fixture","parentTaskId":"parent","state":"\(state)","version":2,
             "updatedAt":"2026-01-01T00:00:00Z",\(details)}
            """.utf8))
        }
        let approval = #""approval":{"id":"a","summary":"Read file","createdAt":"now","tools":[]}"#
        let failed = #""review":{"revision":"r","diff":"","truncated":false,"checks":[{"name":"Test","status":"failed"}]}"#
        let rows = try [task("parent"), task("failed", state: "failed", parent: "parent"), child("review", failed),
                        child("stopping", approval), child("stopped", approval), child("running", approval)]
        let groups = SessionGroups(items: rows, state: nil, archive: true, showProjects: false, mode: .sidebar(search: ""))
        XCTAssertEqual(groups.attention.map(\.id), ["failed", "review", "running"])
        XCTAssertEqual(groups.recent.map(\.id), ["parent", "failed", "review", "running"])
    }

    func testSidebarUsesNewestPageAndIgnoresOnlyTheAcknowledgedFailure() throws {
        let organization = try JSONDecoder().decode(CodeProjects.self, from: Data("""
        {"version":1,"projects":[],"items":[{"sessionId":"failed","pinned":true,
         "acknowledgedFailureId":"one"}]}
        """.utf8))
        func groups(_ failure: String) throws -> SessionGroups {
            let newest = try JSONDecoder().decode(CodeSession.self, from: Data("""
            {"id":"failed","title":"Fix","repository":"Calendar","branch":"main","host":"QA","model":"fixture",
             "state":"failed","version":3,"updatedAt":"now","attentionReason":"failure",
             "failure":{"id":"\(failure)","phase":"execution","outcome":"failed","retryCheck":false}}
            """.utf8))
            return try SessionGroups(items: [task("failed", state: "blocked"), newest, task("failed")],
                                     state: organization, archive: true, showProjects: true,
                                     mode: .sidebar(search: ""))
        }
        let old = try groups("one")
        XCTAssertEqual(old.pinned.map(\.version), [3])
        XCTAssertTrue(old.attention.isEmpty)
        XCTAssertEqual(try groups("two").attention.map(\.id), ["failed"])
    }

    func testSearchKeepsFolderLabelsAndHonorsPermissions() throws {
        let list = try [task("archived"), task("other")]
        let search = try SessionGroups(items: list, state: state(), archive: false, showProjects: false)
        XCTAssertTrue(search.children.isEmpty)
        XCTAssertTrue(search.archived.isEmpty)
        XCTAssertEqual(search.pinned.map(\.id), ["archived"])
        XCTAssertEqual(search.recent.map(\.id), ["other"])
        let folder = try XCTUnwrap(search.assignments["other"]?.projectId)
        XCTAssertEqual(search.folders[folder]?.name, "Website")

        let plain = SessionGroups(items: list, state: nil, archive: true, showProjects: true)
        XCTAssertEqual(plain.recent.map(\.id), ["archived", "other"])
        XCTAssertTrue(plain.assignments.isEmpty && plain.folders.isEmpty)
    }

    func testSidebarPinsAndActiveFiltersRespectArchivedVersion() throws {
        let rows = try [task("older"), task("archived"), task("live", state: "running"),
                        task("blocked", state: "blocked"), task("other")]
        let groups = try SessionGroups(items: rows, state: state(), archive: true,
                                       showProjects: true, mode: .sidebar(search: ""))
        XCTAssertEqual(groups.pinnedProjects.map(\.name), ["Website"])
        XCTAssertEqual(groups.projects.map(\.name), ["Calendar"])
        XCTAssertEqual(groups.recent.map(\.id), ["older", "live", "blocked", "other"])
        XCTAssertEqual(groups.pinned.map(\.id), ["older"])
        XCTAssertEqual(groups.active.map(\.id), ["live"])
        XCTAssertEqual(groups.attention.map(\.id), ["blocked"])
        XCTAssertEqual(groups.archived.map(\.id), ["archived"])
    }

    func testSidebarFindsProjectsAndSessionIdentifiers() throws {
        let rows = try [task("other"), task("live", state: "running")]
        let byName = try SessionGroups(items: rows, state: state(), archive: true,
                                       showProjects: true, mode: .sidebar(search: " Websi "))
        XCTAssertEqual(byName.recent.map(\.id), ["other"])
        XCTAssertTrue(byName.projects.isEmpty)
        XCTAssertEqual(byName.pinnedProjects.map(\.id), ["web"])
        XCTAssertEqual(byName.children["web"]?.map(\.id), ["other"])
        let byID = SessionGroups(items: rows, state: nil, archive: false,
                                 showProjects: false, mode: .sidebar(search: "#LiV"))
        XCTAssertEqual(byID.active.map(\.id), ["live"])
        XCTAssertTrue(byID.folders.isEmpty)
    }

    func testEmptyFolderRemainsDiscoverableWithoutMatchingSessions() throws {
        let folder = try SessionGroups(items: [], state: state(), archive: true,
                                       showProjects: true, mode: .sidebar(search: "Calendar"))
        XCTAssertEqual(folder.projects.map(\.id), ["app"])
        XCTAssertTrue(folder.children.isEmpty)
        XCTAssertTrue(folder.hasResults)
        let missing = try SessionGroups(items: [], state: state(), archive: true,
                                        showProjects: true, mode: .sidebar(search: "Unavailable"))
        XCTAssertFalse(missing.hasResults)
    }
}
