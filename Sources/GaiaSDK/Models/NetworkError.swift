import Foundation

public enum NetworkError: Error {
    case invalidURL
    case noData
    case invalidResponse
    case browserAuthenticationInProgress
    case browserPresentationUnavailable
    case reauthenticationAccountMismatch
    case missingBearerToken
    case httpError(statusCode: Int, message: String?)
    case apiError(statusCode: Int, message: String?, code: String?)
    case encodingFailed(Error)
    case decodingFailed(Error)
}

extension NetworkError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "The request URL is invalid."
        case .noData:
            return "The server returned no data."
        case .invalidResponse:
            return "The server returned an invalid response."
        case .browserAuthenticationInProgress:
            return "Finish the open sign-in or account verification, then try again."
        case .browserPresentationUnavailable:
            return "GAIA couldn’t open the sign-in window. Return to GAIA and try again."
        case .reauthenticationAccountMismatch:
            return "Sign in with the same GAIA account you’re updating."
        case .missingBearerToken:
            return "Please sign in again to continue."
        case .httpError(let statusCode, let message), .apiError(let statusCode, let message, _):
            if statusCode == 401 {
                return "Your session couldn’t be verified. Please sign in again."
            }
            return Self.readableServerMessage(message) ?? Self.fallbackMessage(for: statusCode)
        case .encodingFailed(let error):
            return error.localizedDescription
        case .decodingFailed(let error):
            return error.localizedDescription
        }
    }
}

extension NetworkError {
    /// Gateways can return HTML instead of an API error. Never present that document as UI copy.
    public static func readableServerMessage(_ message: String?) -> String? {
        guard let message = message?.trimmingCharacters(in: .whitespacesAndNewlines),
            !message.isEmpty
        else { return nil }
        let html =
            #"<\s*(?:!doctype\s+html\b|/?(?:html|head|body|title|script|style|div|span|p|h[1-6]|pre|center|br|hr)\b)"#
        guard message.range(of: html, options: [.regularExpression, .caseInsensitive]) == nil else {
            return nil
        }
        return message
    }

    private static func fallbackMessage(for statusCode: Int) -> String {
        switch statusCode {
        case 502, 503:
            return "GAIA is temporarily unavailable. Please try again shortly."
        case 504:
            return "GAIA took too long to respond. Please try again."
        case 500...599:
            return "GAIA couldn’t complete the request. Please try again."
        case 429:
            return "Too many requests. Please wait a moment and try again."
        default:
            return "The request couldn’t be completed (HTTP \(statusCode)). Please try again."
        }
    }
}
