import Foundation
import XCTest

@testable import GaiaSDK

final class RunStreamTests: XCTestCase {
    func testChunkBoundariesMultilinePayloadAndFinalFrame() async throws {
        let input = "id: 7\r\nevent: message\r\ndata: {\r\ndata: \"text\":\"héllo\"}\r\n\r\nevent: end\ndata: null"
        var events: [RunEvent] = []
        try await RunsClient.readFrames(stream(input)) { event in
            events.append(event)
            return true
        }
        XCTAssertEqual(events.map(\.event), ["message", "end"])
        XCTAssertEqual(events.first?.sequence, 7)
        XCTAssertEqual(events.first?.data, .object(["text": .string("héllo")]))
    }

    func testReceiverCanStopForApproval() async throws {
        var received: [String] = []
        try await RunsClient.readFrames(stream("event: approval\n\nevent: extra\n\n")) { event in
            received.append(try XCTUnwrap(event.event))
            return false
        }
        XCTAssertEqual(received, ["approval"])
    }

    private func stream(_ string: String) -> AsyncStream<UInt8> {
        AsyncStream { continuation in
            for byte in string.utf8 { continuation.yield(byte) }
            continuation.finish()
        }
    }
}
