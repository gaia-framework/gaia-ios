import Foundation
import GaiaSDK
import XCTest

final class ConversationPagingTests: XCTestCase {
    func testSourceDisplayDateOmitsUnknownDatesWithoutChangingSourceIdentity() throws {
        let previous = #"{"conversationId":"c","messageId":"m","title":"Launch","timestamp":"1970-01-01T00:00:00.000Z"}"#
        let source = try JSONDecoder().decode(ConversationSource.self, from: Data(previous.utf8))
        XCTAssertNil(ConversationSource.displayDate(for: source.timestamp))
        XCTAssertNil(ConversationSource.displayDate(for: "1969-12-31T19:00:00-05:00"))
        XCTAssertNil(ConversationSource.displayDate(for: nil))
        XCTAssertNil(ConversationSource.displayDate(for: "unknown"))
        XCTAssertNotNil(ConversationSource.displayDate(for: "2026-12-21T20:51:31.085Z"))
        let restored = try JSONDecoder().decode(ConversationSource.self, from: JSONEncoder().encode(source))
        XCTAssertEqual(restored, source)
    }

    func testPartialDetailPreservesTheKnownOwnerForPinReceipts() {
        let current = Chat(id: "c", title: "New", model: "m", pinRevision: 0, userId: "owner", fresh: true)
        let partial = Chat(id: "c", title: "Edited", model: "m", fresh: true)
        let merged = partial.reconcilingCapabilities(with: current)
        XCTAssertEqual(merged.userId, "owner")
        let receipt = Chat(id: "c", title: "Old", model: "m", pinRevision: 1,
                           pinnedAt: "2026-11-01T12:00:00Z", userId: "owner")
        let result = merged.mergingPinReceipt(receipt)
        XCTAssertTrue(result.isPinned)
        XCTAssertEqual(result.title, "Edited")
        XCTAssertEqual(result.fresh, true)
        let other = Chat(id: "c", title: "Other", model: "m", pinRevision: 2, userId: "other")
        XCTAssertTrue(result.mergingPinReceipt(other).isPinned)
        XCTAssertFalse(other.reconcilingCapabilities(with: result).isPinned)
    }

    func testNullablePinRevisionAndOptionalPartialReferences() throws {
        let pin = Chat(id: "c", title: "t", model: "m", pinRevision: 4, pinnedAt: "2026-11-01T12:00:00Z", messagePagingSupported: true)
        let unknown = Chat(id: "c", title: "t", model: "m")
        let stale = Chat(id: "c", title: "t", model: "m", pinRevision: 3)
        let removed = Chat(id: "c", title: "t", model: "m", pinRevision: 5)
        XCTAssertTrue(unknown.reconcilingCapabilities(with: pin).isPinned)
        XCTAssertNil(unknown.reconcilingCapabilities(with: pin, fullList: true).pinRevision)
        for paging in [true, false] {
            let rollback = Chat(id: "c", title: "t", model: "m", messagePagingSupported: paging)
            let current = rollback.reconcilingCapabilities(with: pin)
            XCTAssertNil(current.pinRevision)
            XCTAssertNil(current.pinnedAt)
            XCTAssertFalse(current.isPinned)
            XCTAssertEqual(current.messagePagingSupported, paging)
        }
        XCTAssertEqual(stale.reconcilingCapabilities(with: pin).messagePagingSupported, true)
        XCTAssertTrue(stale.reconcilingCapabilities(with: pin, fullList: true).isPinned)
        XCTAssertFalse(removed.reconcilingCapabilities(with: pin).isPinned)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(removed)) as? [String: Any]
        XCTAssertTrue(json?["pinnedAt"] is NSNull)
        let partial = try JSONDecoder().decode(RunRecoveryPartialMessage.self, from: Data(
            #"{"messageId":"a","contentItems":[],"conversationSources":[{"conversationId":"c","messageId":"m","title":"Earlier"}]}"#.utf8))
        let kept = ConversationSource.matchingSnapshot(incoming: nil, incomingMessageId: "a",
            retained: partial.conversationSources, retainedMessageId: partial.messageId)
        XCTAssertEqual(kept?.first?.messageId, "m")
        XCTAssertNil(ConversationSource.matchingSnapshot(incoming: nil, incomingMessageId: "b",
            retained: kept, retainedMessageId: "a"))
        XCTAssertEqual(ConversationSource.matchingSnapshot(incoming: [], incomingMessageId: "a",
            retained: kept, retainedMessageId: "a"), [])
    }

    private func page(_ range: Range<Int>, count: Int) throws -> (MessagePage, Int) {
        let content = String(repeating: "a", count: 552)
        let body = range.map { #"{"id":"m\#($0)","sequence":\#($0+1),"role":"user","content":"\#(content)"}"# }.joined(separator: ",")
        let before = range.lowerBound == 0 ? "null" : "\"b\(range.lowerBound)\""
        let after = range.upperBound == count ? "null" : "\"a\(range.upperBound)\""
        let data = Data("""
        {"messages":[\(body)],"olderCursor":\(before),"newerCursor":\(after),"latestMessageSequence":\(count),"atLatest":\(range.upperBound == count)}
        """.utf8)
        return (try JSONDecoder().decode(MessagePage.self, from: data), data.count)
    }

    func testOrderedParityThrough100kAndReverseEviction() throws {
        for count in [0, 1, 49, 50, 51, 1_000, 10_000, 50_000, 100_000] {
            var window = MessagePageWindow()
            var upper = count
            var read: [String] = []
            read.reserveCapacity(count)
            let clock = ContinuousClock()
            let start = clock.now
            repeat {
                let lower = max(0, upper-50)
                let pair = try page(lower..<upper, count: count)
                try window.apply(pair.0, for: window.olderCursor.map(MessagePageAnchor.before) ?? .latest)
                let visible = window.messages
                XCTAssertLessThanOrEqual(visible.count, 150)
                XCTAssertEqual(visible.first?.id, count == 0 ? nil : "m\(lower)")
                if upper == count {
                    XCTAssertLessThanOrEqual(visible.count, 50)
                    XCTAssertLessThan(pair.1, 33000)
                    print("Synthetic history \(count), latest \(pair.1) bytes, generate/decode/merge \(start.duration(to: clock.now))")
                }
                read += visible.prefix(upper-lower).reversed().map(\.id)
                upper = lower
            } while window.olderCursor != nil
            XCTAssertEqual(read.reversed().map { $0 }, (0..<count).map { "m\($0)" })
            if count > 150 {
                let end = try XCTUnwrap(window.messages.last?.sequence)
                let newer = try page(end..<min(end+50,count), count: count).0
                let cursor = try XCTUnwrap(window.newerCursor)
                try window.apply(newer, for: .after(cursor))
                XCTAssertEqual(window.messages.last?.id, newer.messages.last?.id)
                XCTAssertThrowsError(try window.apply(newer, for: .after(cursor)))
            }
        }
    }
}


private final class PageTransport: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
    override func startLoading() {
        guard let url = request.url else { return XCTFail("Missing URL") }
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer simulator")
        let pairs = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(uniqueKeysWithValues: pairs.map { ($0.name, $0.value ?? "") })
        let status: Int
        var body = "{}"
        switch (request.httpMethod, url.path) {
        case ("PUT", "/api/v1/conversations/one/pin"):
            var data = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 512)
                while true {
                    let length = stream.read(&bytes, maxLength: bytes.count)
                    guard length > 0 else { break }
                    data.append(contentsOf: bytes.prefix(length))
                }
            }
            let pin = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            XCTAssertEqual(pin?["clientMutationId"] as? String, "attempt")
            XCTAssertEqual(pin?["pinned"] as? Bool, true)
            if pin?["pinRevision"] as? Int == 1 {
                status = 409
            } else {
                XCTAssertEqual(pin?["pinRevision"] as? Int, 2)
                status = 200
                body = #"{"id":"one","model":"m","title":"T","pinRevision":3,"pinnedAt":"2026-12-01T00:00:00Z","hasUnread":true}"#
            }
        case ("GET", "/api/v1/conversations/one/messages/page"):
            status = 200
            switch query["limit"] {
            case "100": XCTAssertEqual(query, ["limit": "100", "before": "cursor=?&a/b", "includeIntermediate": "true"])
            case "1": XCTAssertEqual(query, ["limit": "1", "after": "cursor&b"])
            default: XCTAssertEqual(query, ["limit": "50", "aroundMessageId": "m", "sourceConversationId": "two", "answerMessageId": "answer"])
            }
            body = #"{"messages":[{"id":"m","conversationId":"one","sequence":"55","role":"assistant","content":"Done","conversationSources":[{"conversationId":"two","messageId":"origin","title":"Title"}]}],"atLatest":false,"latestMessageSequence":100000}"#
        case ("GET", "/api/v1/conversations/malformed/messages/page"):
            status = 200
            body = #"{"messages":[{"role":"user","content":"unsaved"}],"atLatest":true}"#
        case ("GET", "/api/v1/conversations/denied/messages/page"): status = 403
        case ("GET", "/api/v1/conversations/missing/messages/page"): status = 404
        case ("GET", "/api/v1/conversations/stale/messages/page"): status = 409
        case ("GET", "/api/v1/conversations/broken/messages/page"): status = 503
        case ("GET", "/api/v1/conversations/legacy/messages"):
            status = 200
            body = #"[{"id":"m","role":"assistant","content":"Legacy"}]"#
        default:
            XCTFail("Unexpected request or automatic fallback")
            status = 500
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status,
            httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension ConversationPagingTests {
    private var conversations: ConversationsClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PageTransport.self]
        return GaiaClient(endpoint: URL(string: "https://gaia.example/api/v1")!,
            session: URLSession(configuration: config)) { _ in "simulator" }.conversations
    }

    func testTypedPinPayloadConflictAndAuthoritativeResult() async throws {
        let client = conversations
        let pinned = try await client.setPin(chatId: "one", pinned: true, pinRevision: 2, clientMutationId: "attempt")
        XCTAssertTrue(pinned.isPinned)
        XCTAssertEqual(pinned.hasUnread, true)
        XCTAssertEqual(pinned.pinRevision, 3)
        do {
            _ = try await client.setPin(chatId: "one", pinned: true, pinRevision: 1, clientMutationId: "attempt")
            XCTFail("Must surface conflict")
        } catch NetworkError.httpError(409, _) { /* The server must reject the conflicting change. */ }
    }

    func testCursorQueryPathsScopeAndNoUnconditionalFallback() async throws {
        let client = conversations
        _ = try await client.fetchMessagePage(chatId: "one", anchor: .before("cursor=?&a/b"), limit: 250, includeIntermediate: true)
        _ = try await client.fetchMessagePage(chatId: "one", anchor: .after("cursor&b"), limit: 0)
        let page = try await client.fetchMessagePage(chatId: "one", anchor:
            .source(messageId: "m", sourceConversationId: "two", answerMessageId: "answer"))
        XCTAssertEqual(page.messages.first?.sequence, 55)
        XCTAssertEqual(page.latestMessageSequence, 100000)
        let encoded = try JSONEncoder().encode(page.messages)
        let saved = try JSONDecoder().decode([Message].self, from: encoded)
        XCTAssertEqual(saved.first?.conversationSources?.first?.messageId, "origin")
        XCTAssertNil(saved.first?.webSources)
        for (id, code) in [("missing", 404), ("denied", 403), ("stale", 409), ("broken", 503)] {
            do {
                _ = try await client.fetchMessagePage(chatId: id)
                XCTFail("Failed page was accepted")
            } catch NetworkError.httpError(let status, _) { XCTAssertEqual(status, code) }
        }
        do {
            _ = try await client.fetchMessagePage(chatId: "malformed")
            XCTFail("An ephemeral ID cannot serve as a paging anchor")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        let legacy = try await client.fetchMessages(chatId: "legacy")
        XCTAssertEqual(legacy.first?.content.first?.text, "Legacy")
    }
}
