import SwiftUI
import LiveKit

@main
struct GaiaApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var settingsManager = SettingsManager()
    @StateObject private var login = LoginViewModel(appRouter: AppRouter())
    @StateObject private var appSession = AppSessionStore()

    init() {
        // Room internals include short-lived subscription credentials; use only our bounded UI errors.
        LiveKitSDK.disableLogging()
    }
 
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--web-sources-acceptance") {
                WebSourcesAcceptanceView()
                    .environmentObject(settingsManager)
            } else if ProcessInfo.processInfo.arguments.contains("--text-draft-acceptance") {
                TextMessageDraftSheet(draft: TextMessageDraft(body: "Draft for review"))
            } else {
                normalRoot
            }
            #else
            normalRoot
            #endif
        }
    }

    private var normalRoot: some View {
        MainView(viewModel: login, appRouter: login.appRouter)
            .environmentObject(login.appRouter)
            .environmentObject(settingsManager)
            .environmentObject(appSession)
            .onOpenURL { url in
                login.appRouter.handleDeepLink(url: url)
            }
    }
}
