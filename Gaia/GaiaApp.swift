import SwiftUI
import LiveKit
import GaiaSDK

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
            } else if let activityFixture {
                NavigationStack {
                    ActivityView(services: activityFixture, destination: nil)
                        .toolbar {
                            if ProcessInfo.processInfo.arguments.contains("--share-activity-link"),
                               let link = URL(string: "https://github.com/example/app/pull/7?discarded=1#fragment") {
                                ShareLink(item: link).accessibilityIdentifier("activity.shareFixture")
                            }
                        }
                }
                    .environmentObject(appSession)
                    .environmentObject(login.appRouter)
                    .environmentObject(settingsManager)
            } else if let identityFixture {
                let assistantId = ProcessInfo.processInfo.environment["GAIA_IDENTITY_UI_ASSISTANT"]
                NavigationStack {
                    AdaptiveIdentityView(owner: assistantId.map(AdaptiveIdentityOwner.assistant) ?? .builtIn,
                                         name: assistantId == nil ? "GAIA" : "Atlas", client: identityFixture.adaptiveIdentity,
                                         projects: identityFixture.projects)
                }
            } else if let memoryFixture {
                NavigationStack { MemoryManagementView(memoryService: MemoryService(apiClient: memoryFixture), projects: ProjectsClient(api: memoryFixture)) }
            } else {
                normalRoot
            }
            #else
            normalRoot
            #endif
        }
    }

    #if DEBUG
    private struct ActivityFixture: ActivityServices {
        let client: GaiaClient
        var activity: ActivityClient { client.activity }
        var insights: InsightsClient { client.insights }
        var workflowsService: WorkflowsService { client.workflows }
    }

    private var activityFixture: ActivityFixture? {
        #if targetEnvironment(simulator)
        let process = ProcessInfo.processInfo
        guard process.arguments.contains("--activity-acceptance"),
              let raw = process.environment["GAIA_ACTIVITY_UI_PORT"], let port = UInt16(raw), port > 0,
              let endpoint = URL(string: "http://127.0.0.1:\(port)/api/v1") else { return nil }
        let session = URLSession(configuration: .ephemeral, delegate: RefuseRedirects(), delegateQueue: nil)
        let bearer = process.environment["GAIA_ACTIVITY_FIXTURE_TOKEN"] ?? "simulator-fixture"
        return .init(client: GaiaClient(endpoint: endpoint, session: session) { _ in bearer })
        #else
        return nil
        #endif
    }

    private var identityFixture: GaiaClient? {
        #if targetEnvironment(simulator)
        let process = ProcessInfo.processInfo
        guard process.arguments.contains("--identity-acceptance"),
              let value = process.environment["GAIA_IDENTITY_UI_PORT"], let port = UInt16(value), port > 0,
              let endpoint = URL(string: "http://127.0.0.1:\(port)/api/v1") else { return nil }
        return GaiaClient(endpoint: endpoint, session: .init(configuration: .ephemeral)) { _ in "simulator-fixture" }
        #else
        return nil
        #endif
    }

    private var memoryFixture: GaiaClient? {
        #if targetEnvironment(simulator)
        let process = ProcessInfo.processInfo
        guard process.arguments.contains("--memory-settings-acceptance"),
              let raw = process.environment["GAIA_MEMORY_UI_PORT"], let port = UInt16(raw), port > 0,
              let endpoint = URL(string: "http://127.0.0.1:\(port)/api/v1") else { return nil }
        // The test relay owns its disposable session. Never load the signed-in user's credentials.
        let client = GaiaClient(endpoint: endpoint, apiKey: "", session: URLSession(configuration: .ephemeral)) { _ in "simulator-fixture" }
        return client
        #else
        return nil
        #endif
    }
    #endif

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
