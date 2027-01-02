import GaiaSDK
import XCTest
@testable import Gaia

final class AssistantPairingStateTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testDevicePlatformNamesPreserveUnknownValues() {
        for (platform, name) in [
            "ios": "iOS", "ipados": "iPadOS", "macos": "macOS",
            "windows": "Windows", "android": "Android", "web": "Web",
            "Other OS": "Other OS"
        ] {
            XCTAssertEqual(PairedCodeDevices.platformName(platform), name)
        }
    }

    private func sample(lifetime: TimeInterval = 90, code: String = "DEMO-ONLY") throws -> CodePairing {
        let data = try JSONEncoder().encode(["code": code, "expiresAt": now.addingTimeInterval(lifetime).ISO8601Format()])
        return try JSONDecoder().decode(CodePairing.self, from: data)
    }

    func testBackgroundAndRetryIgnoreLateResponse() throws {
        var state = AssistantPairingState()
        state.begin()
        let old = try XCTUnwrap(state.request)
        state.begin()
        XCTAssertEqual(state.request, old)
        state.hide()
        XCTAssertEqual(state.notice, .hidden)
        state.begin()
        let current = try XCTUnwrap(state.request)
        XCTAssertNotEqual(current, old)
        state.finish(try sample(), for: old, now: now)
        XCTAssertNil(state.result)
        XCTAssertEqual(state.request, current)
        state.finish(try sample(), for: current, now: now)
        XCTAssertNotNil(state.result)
        state.hide()
        XCTAssertNil(state.result)
        XCTAssertEqual(state.notice, .hidden)
    }

    func testExpirationOnlyAffectsTheCurrentCode() throws {
        var state = AssistantPairingState()
        state.begin()
        let id = try XCTUnwrap(state.request)
        state.finish(try sample(), for: id, now: now)
        state.begin()
        XCTAssertNil(state.request)
        let expiration = try XCTUnwrap(state.result?.expiration)
        state.expire(at: expiration.addingTimeInterval(-1))
        XCTAssertNotNil(state.result)
        state.expire(at: expiration)
        XCTAssertNil(state.result)
        XCTAssertEqual(state.notice, .expired)
    }

    func testEmptyExpiredAndFailedResponsesAreRetryable() throws {
        var state = AssistantPairingState()
        let responses: [CodePairing?] = [nil, try sample(code: "  "), try sample(lifetime: 0)]
        for response in responses {
            state.begin()
            let id = try XCTUnwrap(state.request)
            state.finish(response, for: id, now: now)
            XCTAssertNil(state.request)
            XCTAssertNil(state.result)
            XCTAssertEqual(state.notice, .failed)
        }
    }
}
