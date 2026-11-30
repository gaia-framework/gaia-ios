import GaiaSDK
import AppIntents

struct MyAppShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: VoiceCallIntent(),
            phrases: [
                "Start voice call in \(.applicationName)",
                "Call with \(.applicationName)"
            ],
            shortTitle: "Start Voice Call",
            systemImageName: "headphones"
        )
        AppShortcut(
            intent: OpenGaiaIntent(),
            phrases: [
                "Open \(.applicationName)",
                "Launch \(.applicationName)"
            ],
            shortTitle: "Open GAIA",
            systemImageName: "sparkles"
        )
    }
}
