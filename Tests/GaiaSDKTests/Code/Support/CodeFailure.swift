import Foundation
import GaiaSDK
import XCTest

/// Contract failures checked by the SDK tests. A different error, including a
/// transport failure, must never satisfy a rejection test.
enum CodeFailure: Equatable {
    case invalidResponse
    case invalidURL
    case missingBearerToken
    case http(Int)
    case cancelled
    case unsupportedModel
    case uploadFailed

    func matches(_ error: Error) -> Bool {
        switch error {
        case NetworkError.invalidResponse: return self == .invalidResponse
        case NetworkError.invalidURL: return self == .invalidURL
        case NetworkError.missingBearerToken: return self == .missingBearerToken
        case NetworkError.httpError(let status, _): return self == .http(status)
        case is CancellationError: return self == .cancelled
        case CodeAttachmentError.unsupportedModel: return self == .unsupportedModel
        case CodeAttachmentError.uploadFailed: return self == .uploadFailed
        default: return false
        }
    }
}

func assertCodeFailure(
    _ expected: CodeFailure,
    _ message: String,
    file: StaticString = #filePath,
    line: UInt = #line,
    operation: () async throws -> Void
) async {
    do {
        try await operation()
        XCTFail(message, file: file, line: line)
    } catch {
        XCTAssertTrue(expected.matches(error), "Expected \(expected), received \(error)", file: file, line: line)
    }
}
