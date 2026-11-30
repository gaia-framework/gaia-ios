import GaiaSDK
import AppIntents
import Foundation

struct VoiceCallIntent: AppIntent {
    static var title: LocalizedStringResource = "Start Voice Call"
    static var description = IntentDescription("Opens GAIA directly to the voice call screen.")
    static var openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        UserDefaults.standard.set(
            AppRouter.ShortcutAction.voiceCall.rawValue,
            forKey: AppRouter.pendingShortcutActionKey
        )
        return .result()
    }
}

struct OpenGaiaIntent: AppIntent {
    static var title: LocalizedStringResource = "Open GAIA"
    static var description = IntentDescription("Opens GAIA.")
    static var openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        return .result()
    }
}
