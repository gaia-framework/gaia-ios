import XCTest
@testable import Gaia

final class WebSocketRenewalTests: XCTestCase {
    func testNoNegotiationMakesNoExchangeAndUnknownEventsPassThrough() async throws {
        let f = RenewalFixture(); let client = f.client()
        let consumed = await client.consume(Data("{\"type\":\"voice.session.ready\"}".utf8))
        XCTAssertFalse(consumed)
        await client.credentialsRefreshed()
        try await Task.sleep(nanoseconds: 30_000_000)
        assertEqualValues(await f.exchangeCount(), 0)
        await client.dispose()
    }
    func testDuplicateChallengeAndConcurrentRefreshUseOneExchange() async throws {
        let f = RenewalFixture(); let client = f.client()
        // Keep the exchange in flight while both refresh notifications arrive.
        await f.setDelay(80_000_000)
        _ = try await client.consume(f.challenge())
        await client.credentialsRefreshed(); await client.credentialsRefreshed()
        _ = try await client.consume(f.challenge())
        try await f.waitForMessages(1)
        assertEqualValues(await f.exchangeCount(), 1)
        assertEqualValues(await f.messageCount(), 1)
        await client.dispose()
    }
    func testUncertainAcknowledgmentRetriesSameCommandAndGrantThenFails() async throws {
        let f = RenewalFixture(); let client = f.client(acknowledgment: 20_000_000)
        _ = try await client.consume(f.challenge()); await client.credentialsRefreshed()
        try await Task.sleep(nanoseconds: 130_000_000)
        let messages = await f.messages
        XCTAssertEqual(messages.count, 3); XCTAssertEqual(Set(messages).count, 1)
        assertEqualValues(await f.exchangeCount(), 1); assertEqualValues(await f.failureCount(), 1)
    }
    func testMatchingAcknowledgmentExtendsAuthorityAndCrossedOneDoesNot() async throws {
        let f = RenewalFixture(); let client = f.client(acknowledgment: 100_000_000)
        let expiry = Date().timeIntervalSince1970 * 1_000 + 300_000
        _ = try await client.consume(f.challenge(expiresAt: expiry)); await client.credentialsRefreshed()
        try await f.waitForMessages(1)
        let id = try await f.commandID()
        _ = try await client.consume(f.challenge(type: "connection.auth.renewed", id: id, revision: 1, connection: "wrong", expiresAt: expiry + 300_000))
        try await f.waitForMessages(2)
        assertGreaterValues(await f.messageCount(), 1)
        _ = try await client.consume(f.challenge(type: "connection.auth.renewed", id: id, revision: 1, expiresAt: expiry + 300_000))
        let count = await f.messageCount()
        try await Task.sleep(nanoseconds: 250_000_000)
        assertEqualValues(await f.messageCount(), count); assertEqualValues(await f.failureCount(), 0)
        await client.dispose()
    }
    func testAbsoluteDeadlineWinsWhileExchangeIsSuspended() async throws {
        let f = RenewalFixture(); await f.setDelay(300_000_000); let client = f.client()
        _ = try await client.consume(f.challenge(expiresAt: Date().timeIntervalSince1970 * 1_000 + 60))
        await client.credentialsRefreshed()
        try await Task.sleep(nanoseconds: 140_000_000)
        assertEqualValues(await f.failureCount(), 1); assertEqualValues(await f.messageCount(), 0)
        try await Task.sleep(nanoseconds: 200_000_000)
        assertEqualValues(await f.messageCount(), 0)
    }
    func testDisposeFencesLateProof() async throws {
        let f = RenewalFixture(); await f.setDelay(80_000_000); let client = f.client()
        _ = try await client.consume(f.challenge()); await client.credentialsRefreshed()
        await client.dispose()
        try await Task.sleep(nanoseconds: 120_000_000)
        assertEqualValues(await f.messageCount(), 0); assertEqualValues(await f.failureCount(), 0)
    }
    func testMalformedNegotiatedPayloadFailsClosed() async throws {
        let f = RenewalFixture(); let client = f.client()
        _ = await client.consume(Data("{\"type\":\"connection.auth.challenge\",\"payload\":{}}".utf8))
        assertEqualValues(await f.failureCount(), 1); assertEqualValues(await f.exchangeCount(), 0)
    }
    func testExchangeTimeoutIsBoundedWithoutWaitingForUncooperativeHTTP() async throws {
        let f = RenewalFixture(); await f.setDelay(300_000_000)
        let client = f.client(exchangeTimeout: 20_000_000, retry: 10_000_000)
        _ = try await client.consume(f.challenge()); await client.credentialsRefreshed()
        try await Task.sleep(nanoseconds: 160_000_000)
        assertEqualValues(await f.exchangeCount(), 3); assertEqualValues(await f.failureCount(), 1)
        assertEqualValues(await f.messageCount(), 0)
    }
    func testTwoConsecutiveRenewalsUseNewCommandsAndFenceOldAcknowledgment() async throws {
        let f = RenewalFixture(); let client = f.client()
        let expiry = floor(Date().timeIntervalSince1970 * 1_000 + 300_000)
        _ = try await client.consume(f.challenge(expiresAt: expiry))
        await client.credentialsRefreshed()
        try await f.waitForMessages(1)
        let first = try await f.commandID()
        _ = try await client.consume(f.challenge(type: "connection.auth.renewed", id: first, revision: 1, expiresAt: expiry + 300_000))
        await client.credentialsRefreshed()
        try await f.waitForMessages(2)
        let messages = await f.messages
        XCTAssertEqual(messages.count, 2)
        let command = try JSONSerialization.jsonObject(with: Data(messages[1].utf8)) as! [String: Any]
        let second = try XCTUnwrap(command["id"] as? String)
        XCTAssertNotEqual(second, first)
        _ = try await client.consume(f.challenge(type: "connection.auth.renewed", id: first, revision: 1, expiresAt: expiry + 300_000))
        _ = try await client.consume(f.challenge(type: "connection.auth.renewed", id: second, revision: 2, expiresAt: expiry + 600_000))
        assertEqualValues(await f.exchangeCount(), 2)
        assertEqualValues(await f.failureCount(), 0)
        await client.dispose()
    }

}

private actor RenewalFixture {
    var exchanges = 0; var messages: [String] = []; var failures = 0; var delay: UInt64 = 0
    func setDelay(_ value: UInt64) { delay = value }
    func exchangeCount() -> Int { exchanges }
    func messageCount() -> Int { messages.count }
    func failureCount() -> Int { failures }
    func exchange(_: String) async throws -> WebSocketRenewalClient.Grant {
        exchanges += 1
        // Deliberately uncooperative cancellation exercises late HTTP response fencing.
        if delay > 0 { await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline: .now() + Double(delay) / 1_000_000_000) { continuation.resume() }
        } }
        return .init(grant: "memory-only-proof", expiresAt: Date().timeIntervalSince1970 * 1_000 + 60_000)
    }
    func send(_ data: Data) { messages.append(String(decoding: data, as: UTF8.self)) }
    func fail() { failures += 1 }
    func waitForMessages(_ count: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while messages.count < count {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }
    func commandID() throws -> String {
        let value = try JSONSerialization.jsonObject(with: Data(messages[0].utf8)) as! [String: Any]
        return value["id"] as! String
    }
    nonisolated func client(exchangeTimeout: UInt64 = 1_000_000_000, retry: UInt64 = 2_000_000_000,
                            acknowledgment: UInt64 = 3_000_000_000) -> WebSocketRenewalClient {
        WebSocketRenewalClient(timing: .init(exchangeTimeout: exchangeTimeout, retryDelay: retry, acknowledgmentDelay: acknowledgment),
            exchange: { try await self.exchange($0) }, send: { await self.send($0) }, failed: { _ in await self.fail() })
    }
    nonisolated func challenge(type: String = "connection.auth.challenge", id: String = "",
        revision: Int = 0, connection: String = "connection", expiresAt: Double = Date().timeIntervalSince1970 * 1_000 + 300_000) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["type": type, "id": id, "payload": ["connectionId": connection,
            "revision": revision, "expiresAt": floor(expiresAt), "challenge": "memory-only-challenge"]])
    }
}

private func assertEqualValues<T: Equatable>(_ actual: T, _ expected: T, file: StaticString = #filePath, line: UInt = #line) { XCTAssertEqual(actual, expected, file: file, line: line) }
private func assertGreaterValues<T: Comparable>(_ actual: T, _ expected: T, file: StaticString = #filePath, line: UInt = #line) { XCTAssertGreaterThan(actual, expected, file: file, line: line) }
