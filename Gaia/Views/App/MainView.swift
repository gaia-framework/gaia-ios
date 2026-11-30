import SwiftUI

struct MainView: View {
    @ObservedObject var viewModel: LoginViewModel
    @ObservedObject var appRouter: AppRouter
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var appSession: AppSessionStore
    @State private var showServerPicker = false

    @State private var endingSession = false

    private func changeServer() {
        guard !endingSession else { return }
        endingSession = true
        Task {
            defer { endingSession = false }
            if let services = viewModel.services {
                await PushNotificationManager.shared.disconnect(from: services.notificationService)
                guard services.notificationService === viewModel.services?.notificationService else { return }
            }
            viewModel.disconnectForServerChange()
            appSession.clear()
            showServerPicker = true
        }
    }

    var body: some View {
        Group {
            switch appRouter.currentScreen {
            case .launching:
                SplashView(restoreFailed: viewModel.sessionRestoreFailed, retry: viewModel.checkAndRefreshToken,
                           changeServer: ServerProfile.isSelectable ? changeServer : nil)
            case .login:
                LoginView(viewModel: viewModel, showServerPicker: $showServerPicker)
            case .home:
                if let services = viewModel.services {
                    GaiaTabShellView(services: services, onLogout: {
                        guard !endingSession else { return }
                        endingSession = true
                        Task {
                            defer { endingSession = false }
                            await PushNotificationManager.shared.disconnect(from: services.notificationService)
                            guard services.notificationService === viewModel.services?.notificationService else { return }
                            await viewModel.logout()
                            if viewModel.services == nil {
                                appSession.clear()
                            }
                        }
                    })
                    .environment(\.changeGaiaServer, changeServer)
                    .modifier(GoogleDownloadPresentation(service: services.integrationService))
                } else {
                    Text("Loading services...")
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            viewModel.synchronizeServer()
        }
        .task {
            viewModel.bootstrapSessionIfNeeded()
        }
        .task(id: viewModel.services.map { ObjectIdentifier($0.userEventsService as AnyObject) }) {
            appSession.configure(with: viewModel.services)
            if viewModel.services != nil {
                appSession.handleScenePhaseChange(scenePhase)
                appRouter.consumePendingShortcutAction()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            appSession.handleScenePhaseChange(newPhase)
            if newPhase == .active {
                viewModel.checkAndRefreshToken()
                appSession.resumeSessionIfNeeded()
                appRouter.consumePendingShortcutAction()
            }
        }
    }
    
}

struct MainView_Previews: PreviewProvider {
    static var previews: some View {
        let router = AppRouter()
        MainView(viewModel: LoginViewModel(appRouter: router), appRouter: router)
    }
}
