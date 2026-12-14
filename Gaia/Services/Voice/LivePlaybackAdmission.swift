import Foundation
import GaiaSDK

/// WebSocket fallback only. A device completion can land just after the next packet
/// arrives. Let it free space without growing the queue or blocking the main thread.
enum LivePlaybackAdmission {
    case accepted, busy, invalidated

    static let maximumSamples = 24_000

    // The socket awaits each event serially, so at most one frame can be waiting.
    // Clear, mute and shutdown invalidate the ticket even if output resumes immediately.
    @MainActor
    static func submit(_ attempt: () -> Self) async throws -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + .milliseconds(100)
        while true {
            try Task.checkCancellation()
            switch attempt() {
            case .accepted: return true
            case .invalidated: return false
            case .busy:
                guard clock.now < deadline else { throw VoiceProtocolError.overloaded }
                try await clock.sleep(until: min(deadline, clock.now + .milliseconds(8)))
            }
        }
    }
}
