import Foundation

public enum VoiceProtocolError: Error, LocalizedError {
    case incompatible, malformed, notReady, overloaded, uncertainCommand, invalidImage
    public var errorDescription: String? {
        switch self {
        case .incompatible: return "This voice model requires a compatible GAIA voice protocol."
        case .malformed: return "The voice connection returned invalid data."
        case .notReady: return "The voice session is not ready."
        case .overloaded: return "Voice audio could not keep up. Start a new call."
        case .uncertainCommand:
            return "The connection ended before input was confirmed. Check the conversation before sending it again."
        case .invalidImage: return "Attach up to four images, each up to 8 MiB."
        }
    }
}
