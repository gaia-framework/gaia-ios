import GaiaSDK
import XCTest
@testable import Gaia

final class AnswerStateReviewTests: XCTestCase {
    private typealias Node = InteractiveAnswer.Node

    private func lodging(_ kind: InteractiveAnswer.Kind, labels: [String] = ["Inn", "Ryokan"]) -> Node {
        Node(id: "lodging", parent: "", kind: kind, label: "Stay", value: "110",
             items: labels.map { .init(label: $0, value: "110", detail: "") })
    }

    func testEqualPricesKeepTheirLabelsAndArithmeticAcrossRevisions() throws {
        for kind in [InteractiveAnswer.Kind.options, .select] {
            let original = lodging(kind)
            let selected = try XCTUnwrap(original.decodeChoice("1"))
            XCTAssertEqual(original.initialChoice, original.choice(at: 0))
            XCTAssertEqual(selected, original.choice(at: 1))
            XCTAssertNotEqual(selected, original.initialChoice)
            XCTAssertEqual(original.encodeChoice(selected), "1")
            XCTAssertNil(original.decodeChoice("01"))
            let subtotal = Node(id: "subtotal", parent: "", kind: .metric, label: "Four nights",
                                value: "={lodging} * 4", items: [])
            let answer = InteractiveAnswer(version: 2, title: "Trip", revises: false, nodes: [original, subtotal], bytes: 0)
            let resolved = answer.resolved(["lodging": selected])
            XCTAssertEqual(resolved.map(\.value), ["110", "440"])
            let updated = lodging(kind, labels: ["Ryokan", "Inn"])
            let carried = try XCTUnwrap(updated.carry(selected, from: original))
            XCTAssertEqual(updated.encodeChoice(carried), "0")
            XCTAssertNil(lodging(kind, labels: ["Ryokan", "Ryokan"]).carry(selected, from: original))
        }
    }

    private func makeClient(counter: StateRequestCounter? = nil) throws -> ConversationsClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AnswerStateReviewProtocol.self]
        let endpoint = try XCTUnwrap(URL(string: "https://reviews.invalid/api/v1"))
        let client = GaiaClient(endpoint: endpoint, session: URLSession(configuration: config), allowsRequest: { _ in
            counter?.record()
            return true
        }, bearerToken: { _ in "fixture" })
        return client.conversations
    }

    @MainActor
    private func target(_ part: AnswerPart, earlier: [AnswerPart] = []) -> AnswerChoices.Target {
        .init(conversation: "chat", parts: [part], earlier: earlier,
              authority: OAuthCredentialState.shared.currentAuthority, profile: ServerProfile.current)
    }

    @MainActor
    func testReopeningSecondEqualPriceOptionNeverWrites() async throws {
        let node = lodging(.options)
        let current = target(.init(message: "answer", invocation: "readonly", controls: [node]))
        let client = try makeClient()
        let choices = AnswerChoices()
        for _ in 0..<2 {
            await choices.connect(current, client: client)
            XCTAssertEqual(choices.status, .saved)
            XCTAssertEqual(choices.inputs[node.id], node.choice(at: 1))
            await choices.flush()
        }
    }

    @MainActor
    func testLocalInputCannotBecomeASavedChoiceWhenIDIsReused() async throws {
        let node = lodging(.select)
        let client = try makeClient()
        let choices = AnswerChoices()
        await choices.connect(target(.init(message: "answer", invocation: "readonly", controls: [])), client: client)
        choices.change(node.id, "0")
        choices.change("notes", "view only")
        await choices.connect(target(.init(message: "answer", invocation: "readonly", controls: [node])), client: client)
        XCTAssertEqual(choices.inputs[node.id], node.choice(at: 1))
        XCTAssertEqual(choices.inputs["notes"], "view only")
        XCTAssertEqual(choices.status, .saved)

        await choices.connect(target(.init(message: "other", invocation: "readonly", controls: [node])), client: client)
        XCTAssertNil(choices.inputs["notes"])
    }

    @MainActor
    func testRevealingEarlierMessagesCannotRetryAConflict() async throws {
        let node = lodging(.select)
        let part = AnswerPart(message: "revision", invocation: "conflict", controls: [node])
        let predecessor = AnswerPart(message: "original", invocation: "earlier", controls: [node])
        let choices = AnswerChoices()
        let counter = StateRequestCounter()
        let client = try makeClient(counter: counter)
        await choices.connect(target(part), client: client)
        choices.change("notes", "view only")
        choices.change(node.id, node.choice(at: 0))
        await choices.flush()
        XCTAssertEqual(choices.status, .conflict)
        await choices.connect(target(part, earlier: [predecessor]), client: client)
        XCTAssertEqual(counter.count, 2, "Only the initial GET and the conflicting PUT are allowed")
        XCTAssertEqual(choices.status, .conflict)
        XCTAssertEqual(choices.inputs[node.id], node.choice(at: 0))
        await choices.retry()
        XCTAssertEqual(counter.count, 3, "Load latest should issue exactly one GET")
        XCTAssertEqual(choices.status, .saved)
        XCTAssertEqual(choices.inputs[node.id], node.choice(at: 1))
        XCTAssertEqual(choices.inputs["notes"], "view only")
    }
}

private final class StateRequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0
    func record() { lock.withLock { total += 1 } }
    var count: Int { lock.withLock { total } }
}

private final class AnswerStateReviewProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let code: Int
        switch (request.httpMethod, url.lastPathComponent) {
        case ("GET", "readonly"), ("GET", "conflict"): code = 200
        case ("PUT", "conflict"): code = 409
        default:
            XCTFail("Unexpected state request during restoration")
            code = 400
        }
        let body = code == 200 ? #"{"revision":2,"values":{"lodging":"1"}}"# : #"{"message":"revision conflict"}"#
        let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
