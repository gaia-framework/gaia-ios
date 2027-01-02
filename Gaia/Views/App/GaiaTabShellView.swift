import GaiaSDK
import SwiftUI

extension EnvironmentValues {
    @Entry var libraryRouter: AppRouter?
}

enum GaiaAppTab: String, CaseIterable, Identifiable {
    case home
    case chats
    case voice
    case create
    case more

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home:
            return "Home"
        case .chats:
            return "Chats"
        case .voice:
            return "Voice"
        case .create:
            return "Create"
        case .more:
            return "More"
        }
    }

    var systemImage: String {
        switch self {
        case .home:
            return "house"
        case .chats:
            return "bubble.left.and.bubble.right"
        case .voice:
            return "waveform"
        case .create:
            return "sparkles"
        case .more:
            return "ellipsis"
        }
    }
}

struct GaiaTabShellView: View {
    private struct ConversationRoute: Hashable {
        let id: String
        let runId: String?
        let approvalRequestId: String?
    }

    private enum HomeRoute: Hashable {
        case newChat(opensCamera: Bool)
        case conversation(ConversationRoute)
        case notifications
        case systemStatus
    }

    private enum ChatsRoute: Hashable {
        case newChat(opensCamera: Bool)
        case conversation(ConversationRoute)
    }

    private enum VoiceRoute: Hashable {
        case call
        case translation
    }

    fileprivate enum CreateRoute: Hashable {
        case assistants
        case teams
        case prompts
        case speech
        case mediaLibrary
        case libraryNotification(AppRouter.LibraryDestination)
    }

    enum MoreRoute: Hashable {
        case code(UUID)
        case projects
        case projectFolder(String)
        case projectChat(String, authority: UUID)
        case tasks
        case task(String)
        case activity(AppRouter.PrivateDestination?)
        case activityGoals(InsightScope, String)
        case watcherCheck(id: String, checkId: String)
        case watchers(id: String? = nil, notificationRequest: UUID? = nil)
        case workflows(AppRouter.WorkflowDestination?)
        case insights(AppRouter.InsightDestination?)
        case notifications
        case integrations
        case computers
        case connectedDevices
        case accountAccess
        case systemStatus
        case memory
        case settings
    }

    let services: ServiceBundle
    let onLogout: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var appRouter: AppRouter
    @ObservedObject private var layerEditors = LayerEditorRegistry.shared
    @State private var windowID = UUID()
    @Environment(\.scenePhase) private var phase
    @State private var activitySummary: ActivitySummary?
    @State private var activityAvailable = false
    @State private var selectedTab: GaiaAppTab = .home
    @State private var homePath: [HomeRoute] = []
    @State private var chatsPath: [ChatsRoute] = []
    @State private var voicePath: [VoiceRoute] = []
    @State private var createPath: [CreateRoute] = []
    @State private var morePath: [MoreRoute] = []
    @State private var handledVoiceCallRequestId: UUID?
    @State private var handledNewChatRequestId: UUID?
    @State private var handledConnectedDevicesRequestId: UUID?

    // Replacing the library or chat path would tear down its presented editor.
    // Keep the request queued until this window finishes editing.
    private var editingLayers: Bool { layerEditors.isEditing(in: windowID) }

    private var pendingConversationId: String? {
        editingLayers ? nil : appRouter.activeConversationDestination?.id
    }

    private var pendingVoiceCallRequestId: UUID? {
        appRouter.voiceCallRequestId
    }

    private var pendingNewChatRequestId: UUID? {
        editingLayers ? nil : appRouter.newChatRequest?.id
    }

    private var pendingConnectedDevicesRequestId: UUID? {
        appRouter.connectedDevicesRequestId
    }

    @State private var sidebarVisibility: NavigationSplitViewVisibility = .all
    @State private var preferredCompactColumn: NavigationSplitViewColumn = .detail

    // Keep navigation containers stable across Duo folds. Its native TabView
    // adapts to both displays; tablet/Mac retain their persistent split view.
    private var usesSidebar: Bool {
        UIDevice.current.userInterfaceIdiom == .pad || ProcessInfo.processInfo.isiOSAppOnMac
    }

    var body: some View {
        tabs
            .safeAreaInset(edge: .top, spacing: 0) {
                if !editingLayers {
                    CompanionDock(center: services.voiceService.companion, services: services) { work in
                        selectedTab = .chats
                        preferredCompactColumn = .detail
                        chatsPath = [.conversation(ConversationRoute(id: work.conversation, runId: work.id,
                                                                    approvalRequestId: nil))]
                    }
                }
            }
            .environment(\.layerEditorWindow, windowID)
            .environment(\.libraryRouter, appRouter)
            .onAppear {
                handlePendingConversationNavigation()
                handlePendingVoiceCallNavigation()
                handlePendingNewChatNavigation()
                handlePendingConnectedDevicesNavigation()
            }
            .onChange(of: pendingConversationId) { _, _ in
                handlePendingConversationNavigation()
            }
            .onChange(of: pendingVoiceCallRequestId) { _, _ in
                handlePendingVoiceCallNavigation()
            }
            .onChange(of: pendingNewChatRequestId) { _, _ in
                handlePendingNewChatNavigation()
            }
            .onChange(of: appRouter.watcherRequest, initial: true) { _, id in
                if let id {
                    selectedTab = .more
                    preferredCompactColumn = .detail
                    // A second tap on the same alert can reopen a previously dismissed detail.
                    morePath = [.watchers(id: id, notificationRequest: UUID())]
                    appRouter.watcherRequest = nil
                }
            }
            .onChange(of: editingLayers ? nil : appRouter.libraryRequest, initial: true) { _, destination in
                if let destination {
                    selectedTab = .create
                    preferredCompactColumn = .detail
                    createPath = [.libraryNotification(destination)]
                    appRouter.libraryRequest = nil
                }
            }
            .task(id: editingLayers ? nil : appRouter.activityRequest) {
                await openPendingActivity()
            }
            .task(id: ActivityInvalidation(phase, appSession)) {
                await refreshActivitySummary()
            }
            .task(id: editingLayers ? nil : appRouter.insightRequest) {
                await openPendingInsight()
            }
            .onChange(of: appRouter.workflowRequest, initial: true) { _, destination in
                if let destination {
                    selectedTab = .more
                    preferredCompactColumn = .detail
                    morePath = [.workflows(destination)]
                    appRouter.workflowRequest = nil
                }
            }
            .onChange(of: pendingConnectedDevicesRequestId) { _, _ in
                handlePendingConnectedDevicesNavigation()
            }
    }

    private var sidebar: some View {
        List(GaiaAppTab.allCases) { tab in
            Button {
                selectedTab = tab
                preferredCompactColumn = .detail
            } label: {
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        Text(tab.title)
                    } else {
                        Label(tab.title, systemImage: tab.systemImage)
                    }
                }
                .fontWeight(selectedTab == tab ? .semibold : .regular)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selectedTab == tab ? Color.primary.opacity(0.10) : Color.clear)
            )
            .accessibilityIdentifier("navigation.\(tab.rawValue)")
            .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
        }
        .listStyle(.sidebar)
        .navigationTitle("GAIA")
        .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 300)
    }

    // Explicit section buttons avoid split-view selection resetting the outgoing
    // detail stack. Keep each tab alive, including an unsent chat or active call.
    // The iPad/Mac split view collapses its sidebar without becoming a tab bar.
    private var tabs: some View {
        TabView(selection: $selectedTab) {
            platformNavigation { homeNavigation }
                .tabItem { Label(GaiaAppTab.home.title, systemImage: GaiaAppTab.home.systemImage) }
                .tag(GaiaAppTab.home)
            platformNavigation { chatsNavigation }
                .tabItem { Label(GaiaAppTab.chats.title, systemImage: GaiaAppTab.chats.systemImage) }
                .tag(GaiaAppTab.chats)
            platformNavigation { voiceNavigation }
                .tabItem { Label(GaiaAppTab.voice.title, systemImage: GaiaAppTab.voice.systemImage) }
                .tag(GaiaAppTab.voice)
            platformNavigation { createNavigation }
                .tabItem { Label(GaiaAppTab.create.title, systemImage: GaiaAppTab.create.systemImage) }
                .tag(GaiaAppTab.create)
            platformNavigation { moreNavigation }
                .tabItem { Label(GaiaAppTab.more.title, systemImage: GaiaAppTab.more.systemImage) }
                .tag(GaiaAppTab.more)
        }
    }

    @ViewBuilder
    private func platformNavigation<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if usesSidebar {
            NavigationSplitView(
                columnVisibility: $sidebarVisibility,
                preferredCompactColumn: $preferredCompactColumn
            ) {
                sidebar
            } detail: {
                content()
            }
            .navigationSplitViewStyle(.balanced)
            .toolbar(.hidden, for: .tabBar)
            .ignoresSafeArea(.container, edges: ProcessInfo.processInfo.isiOSAppOnMac ? .top : [])
        } else {
            content()
        }
    }

    private var homeNavigation: some View {
        NavigationStack(path: $homePath) {
            HomeView(
                services: services,
                activity: activitySummary,
                onOpenActivity: {
                    selectedTab = .more
                    preferredCompactColumn = .detail
                    morePath = [.activity(nil)]
                },
                onOpenNewChat: {
                    homePath = [.newChat(opensCamera: false)]
                },
                onContinueConversation: { conversation in
                    homePath = [
                        .conversation(
                            ConversationRoute(
                                id: conversation.id,
                                runId: nil,
                                approvalRequestId: nil
                            )
                        )
                    ]
                },
                onOpenChats: {
                    selectedTab = .chats
                },
                onOpenVoiceCall: {
                    selectedTab = .voice
                    voicePath = [.call]
                },
                onOpenTranslation: {
                    selectedTab = .voice
                    voicePath = [.translation]
                },
                onOpenCreate: {
                    selectedTab = .create
                },
                onOpenNotifications: {
                    homePath = [.notifications]
                },
                onOpenSystemStatus: {
                    homePath = [.systemStatus]
                }
            )
            .navigationDestination(for: HomeRoute.self) { route in
                switch route {
                case .newChat(let opensCamera):
                    ChatView(
                        viewModel: ChatViewModel(services: services, id: nil),
                        services: services,
                        opensCameraOnAppear: opensCamera
                    )
                case .conversation(let conversation):
                    ChatView(
                        viewModel: ChatViewModel(services: services, id: conversation.id, pendingRunId: conversation.runId),
                        services: services
                    )
                case .notifications:
                    NotificationsView(services: services)
                case .systemStatus:
                    SystemStatusView()
                }
            }
        }
    }

    private var chatsNavigation: some View {
        NavigationStack(path: $chatsPath) {
            ChatsView(services: services)
                .navigationDestination(for: ChatsRoute.self) { route in
                    switch route {
                    case .newChat(let opensCamera):
                        ChatView(
                            viewModel: ChatViewModel(services: services, id: nil),
                            services: services,
                            opensCameraOnAppear: opensCamera
                        )
                    case .conversation(let conversation):
                        ChatView(
                            viewModel: ChatViewModel(services: services, id: conversation.id, pendingRunId: conversation.runId),
                            services: services
                        )
                    }
                }
        }
    }

    private var voiceNavigation: some View {
        NavigationStack(path: $voicePath) {
            VoiceHubView(
                onOpenVoiceCall: {
                    voicePath = [.call]
                },
                onOpenTranslation: {
                    voicePath = [.translation]
                }
            )
            .navigationDestination(for: VoiceRoute.self) { route in
                switch route {
                case .call:
                    CallView(services: services)
                case .translation:
                    TranslationView(services: services)
                }
            }
        }
    }

    private var createNavigation: some View {
        NavigationStack(path: $createPath) {
            CreateHubView { route in
                createPath = [route]
            }
            .navigationDestination(for: CreateRoute.self) { route in
                switch route {
                case .assistants:
                    AssistantsView(services: services)
                case .teams:
                    TeamLibrary(clients: TeamClients(services: services))
                case .prompts:
                    PromptsView(services: services)
                case .speech:
                    SpeechToolsView(services: services)
                case .mediaLibrary:
                    MediaLibraryView(services: services)
                case .libraryNotification(let destination):
                    MediaLibraryView(services: services, initialMediaId: destination.mediaId).id(destination.request)
                }
            }
        }
    }

    private func projectsBrowser(_ id: String? = nil) -> some View {
        ProjectsView(services: services, projectID: id) { destination in
            guard morePath.last == (id.map(MoreRoute.projectFolder) ?? .projects) else { return }
            morePath.append(destination)
        }
    }

    private var moreNavigation: some View {
        NavigationStack(path: $morePath) {
            GaiaMoreView(
                codeAPI: services.codeAPI,
                activityAvailable: activityAvailable,
                needsYou: activitySummary?.needsYou ?? 0,
                unreadNotificationCount: unreadNotificationCount,
                isSessionConnected: isSessionConnected,
                onOpenRoute: { route in
                    morePath = [route]
                },
                onLogout: onLogout
            )
            .navigationDestination(for: MoreRoute.self) { route in
                switch route {
                case .code(let authority):
                    if authority == OAuthCredentialState.shared.currentAuthority {
                        CodeSessionsView(client: services.codeAPI, authority: authority, services: services)
                            .assistantGitHubSettings(services, authority: authority)
                            .id(authority)
                    }
                case .projects:
                    projectsBrowser()
                case .projectFolder(let id):
                    projectsBrowser(id)
                case .projectChat(let id, let authority):
                    ProjectChatDestination(services: services, chatID: id, authority: authority)
                case .watcherCheck(let id, let checkId):
                    OriginatingWatcherCheckView(id: id, checkId: checkId, service: services.watchersService)
                        .id(OAuthCredentialState.shared.currentAuthority)
                case .watchers(let id, _):
                    WatchersView(service: services.watchersService, tools: services.toolService, devices: services.connectedDeviceService, initialID: id)
                case .task(let id):
                    ScheduledTasksView(services: services, taskID: id)
                case .activityGoals(let scope, let label):
                    InsightContinuityView(services: services, scope: scope, destination: label)
                case .activity(let destination):
                    ActivityView(services: services, destination: destination)
                        .id(destination?.request)
                case .insights(let destination):
                    InsightsView(services: services, destination: destination)
                        .id(destination?.request)
                case .workflows(let destination):
                    WorkflowsView(service: services.workflowsService, destination: destination) {
                        guard selectedTab == .more, morePath.last == route else { return }
                        morePath.append(.workflows($0))
                    }
                    .id(OAuthCredentialState.shared.currentAuthority)
                case .tasks:
                    ScheduledTasksView(services: services)
                case .notifications:
                    NotificationsView(services: services)
                case .integrations:
                    IntegrationsView(services: services)
                case .computers:
                    ComputersView(services: services)
                case .connectedDevices:
                    ConnectedDevicesView(services: services)
                case .accountAccess:
                    AccountAccessView(services: services)
                case .systemStatus:
                    SystemStatusView()
                case .memory:
                    MemoryManagementView(services: services)
                case .settings:
                    SettingsView(services: services)
                }
            }
        }
    }

    @EnvironmentObject private var appSession: AppSessionStore

    private var unreadNotificationCount: Int {
        appSession.areNotificationsHydrated ? appSession.unreadNotificationCount : 0
    }

    private var isSessionConnected: Bool {
        appSession.isSessionConnected
    }

    private func refreshActivitySummary() async {
        guard phase == .active else { activitySummary = nil; return }
        do {
            try await Task.sleep(for: .milliseconds(200))
            if !activityAvailable {
                let capabilities = try await services.activity.capabilities()
                try Task.checkCancellation()
                guard capabilities.enabled else { activitySummary = nil; return }
                activityAvailable = true
            }
            let value = try await services.activity.summary()
            try Task.checkCancellation()
            activitySummary = value
        } catch {
            guard !Task.isCancelled else { return }
            activitySummary = nil
            if ActivityProblem.denied(error) { activityAvailable = false }
        }
    }

    private func openPendingActivity() async {
        guard !editingLayers, let destination = appRouter.activityRequest else { return }
        defer {
            if !Task.isCancelled, appRouter.activityRequest == destination { appRouter.activityRequest = nil }
        }
        guard destination.isCurrent else { return }
        if let noticeID = destination.pushNotificationID ?? destination.inboxNotificationID {
            let records: [AppNotification]
            if destination.pushNotificationID != nil {
                guard let page = try? await services.notificationService.listNotifications(limit: 100) else { return }
                records = page.notifications
            } else {
                records = appSession.notifications
            }
            guard !Task.isCancelled, destination.isCurrent, appRouter.activityRequest == destination,
                  let notification = records.first(where: { $0.id == noticeID }),
                  let verified = AppRouter.activityTarget(notification, frontend: ServerProfile.current?.frontend),
                  verified.id == destination.id else { return }
            if !notification.read { await appSession.markNotificationRead(noticeID) }
        }
        guard !Task.isCancelled, destination.isCurrent, appRouter.activityRequest == destination else { return }
        selectedTab = .more
        preferredCompactColumn = .detail
        morePath = [.activity(destination)]
    }

    private func openPendingInsight() async {
        guard !editingLayers, let destination = appRouter.insightRequest else { return }
        defer {
            if !Task.isCancelled, appRouter.insightRequest == destination { appRouter.insightRequest = nil }
        }
        guard destination.isCurrent else { return }
        if let pushID = destination.pushNotificationID {
            // A relative APNs link alone cannot identify the original owner or deployment.
            let page = try? await services.notificationService.listNotifications(limit: 100)
            guard !Task.isCancelled, destination.isCurrent, appRouter.insightRequest == destination,
                  let notification = page?.notifications.first(where: { $0.id == pushID && !$0.archived }),
                  notification.type == "insight.available", let action = notification.action, action.type == "open_insight",
                  let verified = AppRouter.insightTarget(id: action.targetId, href: action.href,
                                                         frontend: ServerProfile.current?.frontend),
                  verified.id == destination.id else { return }
            if !notification.read {
                _ = try? await services.notificationService.markNotificationRead(pushID)
            }
        }
        guard !Task.isCancelled, destination.isCurrent, appRouter.insightRequest == destination else { return }
        var resolved = destination
        if let id = destination.id, let item = try? await services.insights.detail(id),
           item.id == id, item.assistantId == nil {
            guard !Task.isCancelled, destination.isCurrent, appRouter.insightRequest == destination else { return }
            resolved.projectID = item.projectId
            if let notificationID = destination.pushNotificationID ?? destination.inboxNotificationID {
                appSession.recordInsightReceipt(notificationID, item: item, target: destination)
            }
        }
        guard !Task.isCancelled, destination.isCurrent, appRouter.insightRequest == destination else { return }
        selectedTab = .more
        preferredCompactColumn = .detail
        morePath = [.insights(resolved)]
    }

    private func handlePendingConversationNavigation() {
        guard !editingLayers, let destination = appRouter.consumeActiveConversationDestination() else {
            return
        }

        selectedTab = .chats
        chatsPath = [
            .conversation(
                ConversationRoute(
                    id: destination.id,
                    runId: destination.runId,
                    approvalRequestId: destination.approvalRequestId
                )
            )
        ]
    }

    private func handlePendingVoiceCallNavigation() {
        guard let requestId = appRouter.voiceCallRequestId else {
            return
        }

        guard handledVoiceCallRequestId != requestId else {
            appRouter.voiceCallRequestId = nil
            return
        }

        handledVoiceCallRequestId = requestId
        selectedTab = .voice
        voicePath = [.call]
        appRouter.voiceCallRequestId = nil
    }

    private func handlePendingNewChatNavigation() {
        guard !editingLayers, let request = appRouter.newChatRequest else {
            return
        }

        guard handledNewChatRequestId != request.id else {
            appRouter.newChatRequest = nil
            return
        }

        handledNewChatRequestId = request.id
        selectedTab = .chats
        chatsPath = [.newChat(opensCamera: request.opensCamera)]
        appRouter.newChatRequest = nil
    }

    private func handlePendingConnectedDevicesNavigation() {
        guard let requestId = appRouter.connectedDevicesRequestId else {
            return
        }

        guard handledConnectedDevicesRequestId != requestId else {
            appRouter.connectedDevicesRequestId = nil
            return
        }

        handledConnectedDevicesRequestId = requestId
        selectedTab = .more
        morePath = [.connectedDevices]
        appRouter.connectedDevicesRequestId = nil
    }
}

private struct VoiceHubView: View {
    let onOpenVoiceCall: () -> Void
    let onOpenTranslation: () -> Void

    var body: some View {
        List {
            Section {
                HubHeader(
                    subtitle: "Talk with GAIA or translate a conversation.",
                    systemImage: "waveform",
                    tint: Color.gaiaAccentCyan
                )
                .listRowInsets(EdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 0))
                .listRowBackground(Color.clear)
            }

            Section("Realtime") {
                HubRow(
                    title: "Voice Call",
                    subtitle: "Talk with GAIA in a live session",
                    systemImage: "headphones",
                    tint: Color.gaiaAccentCyan,
                    action: onOpenVoiceCall
                )

                HubRow(
                    title: "Live Translation",
                    subtitle: "Translate speech with text and audio output",
                    systemImage: "translate",
                    tint: Color.gaiaAccentMint,
                    action: onOpenTranslation
                )
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.automatic)
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Voice")
        .gaiaLibraryTitleDisplayMode()
    }
}

private struct CreateHubView: View {
    let onOpenRoute: (GaiaTabShellView.CreateRoute) -> Void

    var body: some View {
        List {
            Section {
                HubHeader(
                    subtitle: "Create an assistant, save a prompt or make media.",
                    systemImage: "sparkles",
                    tint: Color.gaiaAccentIndigo
                )
                .listRowInsets(EdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 0))
                .listRowBackground(Color.clear)
            }

            Section("Chat assets") {
                HubRow(
                    title: "Assistants",
                    subtitle: "Models, identities, and task specialists",
                    systemImage: "person.fill",
                    tint: Color.gaiaAccentMint
                ) {
                    onOpenRoute(.assistants)
                }

                HubRow(
                    title: "Agent Teams",
                    subtitle: "Manage specialist roles and reusable plans",
                    systemImage: "person.3.fill",
                    tint: Color.gaiaAccentBlue
                ) {
                    onOpenRoute(.teams)
                }

                HubRow(
                    title: "Prompts",
                    subtitle: "Reusable templates and variables",
                    systemImage: "text.badge.star",
                    tint: Color.gaiaAccentIndigo
                ) {
                    onOpenRoute(.prompts)
                }
            }

            Section("Media") {
                HubRow(
                    title: "Speech",
                    subtitle: "Create audio, transcribe, and translate",
                    systemImage: "waveform",
                    tint: Color.gaiaAccentAmber
                ) {
                    onOpenRoute(.speech)
                }

                HubRow(
                    title: "Media Library",
                    subtitle: "Create and manage images and videos",
                    systemImage: "photo.on.rectangle.angled",
                    tint: Color.gaiaAccentBlue
                ) {
                    onOpenRoute(.mediaLibrary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.automatic)
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Create")
        .gaiaLibraryTitleDisplayMode()
    }
}

private struct GaiaMoreView: View {
    let codeAPI: GaiaClient
    @Environment(\.scenePhase) private var phase
    @State private var codeAuthority: UUID?
    @State private var canPairCode = false
    let activityAvailable: Bool
    let needsYou: Int
    let unreadNotificationCount: Int
    let isSessionConnected: Bool
    let onOpenRoute: (GaiaTabShellView.MoreRoute) -> Void
    let onLogout: () -> Void

    var body: some View {
        List {
            Section("Work") {
                if let codeAuthority, codeAuthority == OAuthCredentialState.shared.currentAuthority {
                    MoreRow(title: "Code", subtitle: canPairCode ? "Review tasks or pair GAIA Code" : "Track tasks and review changes",
                            systemImage: "chevron.left.forwardslash.chevron.right", tint: Color.gaiaAccentBlue) {
                        onOpenRoute(.code(codeAuthority))
                    }
                    .accessibilityIdentifier("navigation.code")
                }
                MoreRow(title: "Projects", subtitle: "Project chats, knowledge and memories", systemImage: "folder", tint: Color.gaiaAccentBlue) {
                    onOpenRoute(.projects)
                }

                MoreRow(
                    title: "Tasks",
                    subtitle: "Reminders and scheduled AI work",
                    systemImage: "calendar.badge.clock",
                    tint: Color.gaiaAccentBlue
                ) {
                    onOpenRoute(.tasks)
                }

                if activityAvailable {
                    MoreRow(title: "Activity", subtitle: "Work GAIA is doing for you",
                            systemImage: "list.bullet.rectangle", tint: Color.gaiaAccentBlue) {
                        onOpenRoute(.activity(nil))
                    }
                    .badge(needsYou)
                    .accessibilityIdentifier("navigation.activity")
                }

                MoreRow(title: "Insights", subtitle: "Your private inbox and briefing", systemImage: "lightbulb", tint: Color.gaiaAccentBlue) {
                    onOpenRoute(.insights(nil))
                }
                .accessibilityIdentifier("navigation.insights")
                MoreRow(title: "Watchers", subtitle: "Conditions, alerts and check history", systemImage: "eye", tint: Color.gaiaAccentBlue) {
                    onOpenRoute(.watchers())
                }

                MoreRow(title: "Workflows", subtitle: "Design, run and review workflows", systemImage: "point.3.connected.trianglepath.dotted", tint: Color.gaiaAccentBlue) {
                    onOpenRoute(.workflows(nil))
                }

                MoreRow(
                    title: "Notifications",
                    subtitle: unreadNotificationCount > 0 ? "\(unreadNotificationCount) unread" : "Inbox and archived items",
                    systemImage: "bell.badge.fill",
                    tint: Color.gaiaAccentIndigo
                ) {
                    onOpenRoute(.notifications)
                }

            }

            Section("Connections") {
                MoreRow(
                    title: "Integrations",
                    subtitle: "Manage connected accounts and services",
                    systemImage: "puzzlepiece.extension",
                    tint: Color.gaiaAccentBlue
                ) {
                    onOpenRoute(.integrations)
                }

                MoreRow(title: "Computers", subtitle: "Workspaces and desktops", systemImage: "desktopcomputer", tint: Color.gaiaAccentMint) {
                    onOpenRoute(.computers)
                }

                MoreRow(
                    title: "Connected Devices",
                    subtitle: "Local agents and device keys",
                    systemImage: "desktopcomputer.and.macbook",
                    tint: Color.gaiaAccentMint
                ) {
                    onOpenRoute(.connectedDevices)
                }

                MoreRow(
                    title: "Account Access",
                    subtitle: "Passkeys and sign-ins",
                    systemImage: "person.crop.circle.badge.checkmark",
                    tint: Color.gaiaAccentCyan
                ) {
                    onOpenRoute(.accountAccess)
                }
            }

            Section("Preferences and status") {
                MoreRow(
                    title: "System Status",
                    subtitle: isSessionConnected ? "Online" : "Reconnecting",
                    systemImage: isSessionConnected ? "waveform.path.ecg" : "arrow.triangle.2.circlepath",
                    tint: isSessionConnected ? .green : .orange
                ) {
                    onOpenRoute(.systemStatus)
                }

                MoreRow(
                    title: "Memory",
                    subtitle: "Saved memories and learning preferences",
                    systemImage: "brain.head.profile",
                    tint: Color.gaiaAccentIndigo
                ) {
                    onOpenRoute(.memory)
                }

                MoreRow(
                    title: "Settings",
                    subtitle: "Models, voice, realtime, and tools",
                    systemImage: "gearshape.fill",
                    tint: Color.gaiaMutedText
                ) {
                    onOpenRoute(.settings)
                }
            }

            Section {
                Button(role: .destructive, action: onLogout) {
                    Label("Logout", systemImage: "arrow.backward.circle")
                }
            } footer: {
                Text("Signing out also ends access for GAIA Code devices authorized by this sign-in.")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.automatic)
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("More")
        .gaiaLibraryTitleDisplayMode()
        .task(id: phase) {
            guard phase == .active else { return }
            let authority = OAuthCredentialState.shared.currentAuthority
            let catalog = try? await codeAPI.codeSessions.capabilities()
            guard !Task.isCancelled, authority == OAuthCredentialState.shared.currentAuthority else { return }
            canPairCode = catalog?.canPair == true
            codeAuthority = catalog?.available == true ? authority : nil
        }
    }
}

private struct HubHeader: View {
    let subtitle: String
    let systemImage: String
    let tint: Color

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.title3.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(tint)
                .frame(width: 44, height: 44)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
                .accessibilityHidden(true)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }
}

struct HubRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let subtitle: String
    let systemImage: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                if !typeSize.isAccessibilitySize {
                    Image(systemName: systemImage)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(tint)
                        .frame(width: 38, height: 38)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(tint.opacity(0.13))
                        )
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.primary)

                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(Color.gaiaMutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !typeSize.isAccessibilitySize {
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct MoreRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let subtitle: String
    let systemImage: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                if !typeSize.isAccessibilitySize {
                    Image(systemName: systemImage)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(tint)
                        .frame(width: 30, height: 30)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)

                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(Color.gaiaMutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !typeSize.isAccessibilitySize {
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
