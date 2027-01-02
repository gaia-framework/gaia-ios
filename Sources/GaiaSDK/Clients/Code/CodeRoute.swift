/// Relative paths for the Code API. The server origin comes from the active GaiaClient.
/// Authenticated workspace requests must stay under the same versioned Code prefix.
enum CodeRoute: String {
    case capabilities
    case targets
    case repositoryStatus = "repositories/status"
    case githubRepositories = "github/repositories"
    case sessions
    case attachments
    case projects
    case routines
    case schedules
    case workflow
    case devices
    case devicePolicy = "devices/policy"
    case enrollDevice = "devices/enroll"
    case approveDevice = "devices/approve"
    case deviceChallenge = "devices/challenge"
    case resumeDevice = "devices/resume"
    case forgetDevice = "devices/forget"
    case pairings
    case exchange
    case renew
    case logout
    case speech
    case speechRead = "speech/read"
    case voiceStart = "voice/start"
    case voiceExchange = "voice/exchange"
    case voiceStop = "voice/stop"
    case voiceHistory = "voice/history"
    case voiceReplay = "voice/replay"

    static let apiRoot = ["", "api", "v1"].joined(separator: "/")
    static let prefix = ["", "code", ""].joined(separator: "/")
    static let pairedPrefix = apiRoot + prefix

    var path: String { Self.prefix + rawValue }
}
