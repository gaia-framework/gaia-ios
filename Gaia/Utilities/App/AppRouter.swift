import Foundation

@MainActor
class AppRouter: ObservableObject {
    nonisolated static let pendingShortcutActionKey = "gaia.pendingShortcutAction"

    enum ShortcutAction: String {
        case voiceCall
        case newChat
        case cameraChat
    }

    struct NewChatRequest: Equatable {
        let id: UUID
        let opensCamera: Bool
    }

    @Published var currentScreen: AppScreen = .launching
    @Published var activeConversationDestination: ConversationDestination?
    @Published var voiceCallRequestId: UUID?
    @Published var newChatRequest: NewChatRequest?
    @Published var watcherRequest: String?
    typealias InsightDestination = PrivateDestination
    struct PrivateDestination: Hashable {
        var activity = false
        let id: String?
        let request = UUID()
        let authority = OAuthCredentialState.shared.currentAuthority
        private let profile = ServerProfile.current
        var pushNotificationID: String?
        var inboxNotificationID: String?
        /// Only populated from an authenticated detail response. Never resolved from a URL.
        var projectID: String?

        func hash(into hasher: inout Hasher) { hasher.combine(request) }

        var isCurrent: Bool {
            profile != nil && profile == ServerProfile.current && authority == OAuthCredentialState.shared.currentAuthority
        }

        init() { id = nil }

        init?(_ id: String) {
            guard (1...128).contains(id.utf8.count),
                  id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                      || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
            self.id = id
        }
    }
    @Published var activityRequest: PrivateDestination?
    @Published var insightRequest: InsightDestination?
    struct LibraryDestination: Hashable {
        let mediaId: String?
        let request = UUID()
    }
    @Published var libraryRequest: LibraryDestination?
    enum WorkflowDestination: Hashable { case definition(String), execution(String) }
    @Published var workflowRequest: WorkflowDestination?
    @Published var connectedDevicesRequestId: UUID?
    @Published var integrationRefreshToken = UUID()
    @Published var googleIntegrationCallback: URL?
    @Published var microsoftIntegrationCallback: URL?

    private var pushObserverToken: NSObjectProtocol?

    struct ConversationDestination: Hashable, Identifiable {
        let id: String
        let runId: String?
        let approvalRequestId: String?
    }

    enum AppScreen {
        case launching
        case login
        case home
    }

    init() {
        pushObserverToken = NotificationCenter.default.addObserver(
            forName: .gaiaPushNotificationOpened,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            Task { @MainActor in
                self.handlePushNotificationOpen(notification.userInfo)
            }
        }
        // The tap may have reached the launch delegate before SwiftUI created
        // the router. The authenticated shell still verifies the notification.
        if let tap = InsightPushHandoff.shared.take(), tap.isCurrent {
            if tap.activity { activityRequest = tap } else { insightRequest = tap }
        }
    }

    deinit {
        if let pushObserverToken {
            NotificationCenter.default.removeObserver(pushObserverToken)
        }
    }

    /// Handles deep links from native shortcuts, notifications, and account linking.
    func handleDeepLink(url: URL) {
        if Self.isActivityLink(url.absoluteString) {
            activityRequest = Self.activityDestination(url.absoluteString, frontend: ServerProfile.current?.frontend)
            return
        }
        if let destination = Self.insightDestination(url.absoluteString, frontend: ServerProfile.current?.frontend) {
            insightRequest = destination
            return
        }
        if Self.isInsightLink(url.absoluteString) { return }
        if GoogleIntegrationCallback.isEndpoint(url) {
            if GoogleIntegrationCallback.hasGoogleFields(url) {
                if MicrosoftIntegrationCallback.transactionId(url) != nil { microsoftIntegrationCallback = url }
                else if GoogleIntegrationCallback.transactionId(url) != nil { googleIntegrationCallback = url }
                else { return }
            }
            integrationRefreshToken = UUID()
            return
        }

        if url.scheme == "gaiaai" && url.host == "connected-devices" {
            requestConnectedDevices()
            return
        }

        if url.scheme == "gaiaai" && url.host == "voice-call" {
            requestVoiceCall()
            return
        }

        if url.scheme == "gaiaai" && url.host == "new-chat" {
            requestNewChat(opensCamera: false)
            return
        }

        if url.scheme == "gaiaai" && url.host == "camera-chat" {
            requestNewChat(opensCamera: true)
            return
        }

        if let library = Self.libraryDestination(url.absoluteString, frontend: ServerProfile.current?.frontend) {
            libraryRequest = library
            return
        }
        if let destination = Self.workflowDestination(url.absoluteString, frontend: ServerProfile.current?.frontend) {
            workflowRequest = destination
            return
        }
        if let id = Self.watcherID(from: url.absoluteString, frontend: ServerProfile.current?.frontend) {
            watcherRequest = id
            return
        }
        if let destination = conversationDestination(from: url) {
            openConversation(destination)
        }
    }

    /// Navigate to the Home screen
    func navigateToHome() {
        currentScreen = .home
    }

    func navigateToLogin() {
        activityRequest = nil
        insightRequest = nil
        if currentScreen == .home {
            // Deferred editor navigation belongs only to the session that received it.
            libraryRequest = nil
            activeConversationDestination = nil
            newChatRequest = nil
        }
        currentScreen = .login
    }

    @discardableResult
    func consumePendingShortcutAction() -> Bool {
        guard currentScreen == .home,
              let rawAction = UserDefaults.standard.string(forKey: Self.pendingShortcutActionKey) else {
            return false
        }

        UserDefaults.standard.removeObject(forKey: Self.pendingShortcutActionKey)

        switch ShortcutAction(rawValue: rawAction) {
        case .voiceCall:
            requestVoiceCall()
        case .newChat:
            requestNewChat(opensCamera: false)
        case .cameraChat:
            requestNewChat(opensCamera: true)
        case nil:
            break
        }

        return true
    }

    func consumeActiveConversationDestination() -> ConversationDestination? {
        let destination = activeConversationDestination
        activeConversationDestination = nil
        return destination
    }

    private func handlePushNotificationOpen(_ userInfo: [AnyHashable: Any]?) {
        if let request = userInfo?[InsightPushHandoff.key] as? UUID {
            if let tap = InsightPushHandoff.shared.take(request), tap.isCurrent {
                if tap.activity { activityRequest = tap } else { insightRequest = tap }
            }
            return
        }
        guard let rawURL = userInfo?[PushNotificationManager.notificationURLUserInfoKey] as? String else { return }
        if Self.isActivityLink(rawURL) {
            guard var target = Self.activityDestination(rawURL, frontend: ServerProfile.current?.frontend),
                  let id = userInfo?[PushNotificationManager.notificationIdUserInfoKey] as? String,
                  !id.isEmpty, id.utf8.count <= 128 else { return }
            target.pushNotificationID = id
            activityRequest = target
            return
        }
        if var destination = Self.insightDestination(rawURL, frontend: ServerProfile.current?.frontend) {
            guard let id = userInfo?[PushNotificationManager.notificationIdUserInfoKey] as? String,
                  !id.isEmpty else { return }
            destination.pushNotificationID = id
            insightRequest = destination
            return
        }
        if Self.isInsightLink(rawURL) { return }
        if let library = Self.libraryDestination(rawURL, frontend: ServerProfile.current?.frontend) {
            libraryRequest = library
            return
        }
        if let destination = Self.workflowDestination(rawURL, frontend: ServerProfile.current?.frontend) {
            workflowRequest = destination
            return
        }
        if let id = Self.watcherID(from: rawURL, frontend: ServerProfile.current?.frontend) {
            watcherRequest = id
            return
        }
        if let url = resolvedURL(from: rawURL), let destination = conversationDestination(from: url) {
            openConversation(destination)
        }
    }

    nonisolated static func isActivityLink(_ link: String) -> Bool {
        URLComponents(string: link)?.path.split(separator: "/").first == "activity"
    }

    nonisolated static func activityDestination(_ link: String, frontend: URL?) -> PrivateDestination? {
        var destination = privateDestination(link, prefix: "/activity", frontend: frontend)
        destination?.activity = true
        return destination
    }

    nonisolated static func activityTarget(id: String?, href: String?, frontend: URL?) -> PrivateDestination? {
        guard frontend != nil else { return nil }
        if let href {
            guard let link = activityDestination(href, frontend: frontend), id == nil || link.id == id else { return nil }
            return link
        }
        guard let id, var target = PrivateDestination(id) else { return nil }
        target.activity = true
        return target
    }

    nonisolated static func insightDestination(_ link: String, frontend: URL?) -> InsightDestination? {
        privateDestination(link, prefix: "/insights", frontend: frontend)
    }

    private nonisolated static func privateDestination(_ link: String, prefix: String, frontend: URL?) -> PrivateDestination? {
        guard let frontend, let parts = URLComponents(string: link),
              parts.scheme == "https" || (parts.host == nil && link.hasPrefix("/") && !link.hasPrefix("//")),
              let url = URL(string: link, relativeTo: frontend)?.absoluteURL,
              ServerProfile.sharesHTTPSOrigin(url, frontend),
              parts.query == nil, parts.fragment == nil, parts.user == nil, parts.password == nil else { return nil }
        if parts.percentEncodedPath == prefix { return PrivateDestination() }
        guard parts.percentEncodedPath.hasPrefix(prefix + "/") else { return nil }
        return PrivateDestination(String(parts.percentEncodedPath.dropFirst(prefix.count + 1)))
    }

    nonisolated static func isInsightLink(_ link: String) -> Bool {
        URLComponents(string: link)?.path.split(separator: "/").first == "insights"
    }

    nonisolated static func insightTarget(id: String?, href: String?, frontend: URL?) -> InsightDestination? {
        guard let frontend else { return nil }
        if let href {
            guard let link = insightDestination(href, frontend: frontend), id == nil || link.id == id else { return nil }
            return link
        }
        return id.flatMap(InsightDestination.init)
    }

    nonisolated static func watcherID(from link: String, frontend: URL?) -> String? {
        guard let frontend, let url = URL(string: link, relativeTo: frontend)?.absoluteURL,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.path == "/watchers", components.fragment == nil else { return nil }
        let identifiers = (components.queryItems ?? []).filter { $0.name == "watcher" }
        components.query = nil
        guard let origin = components.url, ServerProfile.sharesHTTPSOrigin(origin, frontend),
              identifiers.count == 1, let id = identifiers.first?.value, !id.isEmpty else { return nil }
        return id
    }

    nonisolated static func libraryDestination(_ link: String, frontend: URL?) -> LibraryDestination? {
        guard let frontend, let url = URL(string: link, relativeTo: frontend)?.absoluteURL,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.path == "/library", parts.fragment == nil else { return nil }
        let ids = parts.queryItems?.filter { $0.name == "video" || $0.name == "image" || $0.name == "music" } ?? []
        parts.query = nil
        guard let origin = parts.url, ServerProfile.sharesHTTPSOrigin(origin, frontend) else { return nil }
        if ids.isEmpty { return LibraryDestination(mediaId: nil) }
        guard ids.count == 1, let id = ids[0].value,
              id.range(of: #"^[a-zA-Z0-9_-]{1,160}$"#, options: .regularExpression) != nil else { return nil }
        return LibraryDestination(mediaId: id)
    }

    nonisolated static func workflowDestination(_ link: String, frontend: URL?) -> WorkflowDestination? {
        guard let frontend, let url = URL(string: link, relativeTo: frontend)?.absoluteURL,
              ServerProfile.sharesHTTPSOrigin(url, frontend),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.query == nil, components.fragment == nil else { return nil }
        let parts = components.path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].isEmpty, !parts[2].isEmpty, parts[2] != ".", parts[2] != "..",
              parts[2].utf8.count <= 160, !parts[2].contains("\\") else { return nil }
        switch parts[1] {
        case "workflows": return .definition(String(parts[2]))
        case "workflow-executions": return .execution(String(parts[2]))
        default: return nil
        }
    }

    func openConversation(_ destination: ConversationDestination) {
        activeConversationDestination = destination
    }

    private func requestVoiceCall() {
        voiceCallRequestId = UUID()
    }

    private func requestNewChat(opensCamera: Bool) {
        newChatRequest = NewChatRequest(id: UUID(), opensCamera: opensCamera)
    }

    func requestConnectedDevices() {
        connectedDevicesRequestId = UUID()
    }

    private func resolvedURL(from rawValue: String) -> URL? {
        if let url = URL(string: rawValue), url.scheme != nil {
            return url
        }

        let trimmedBaseURL = AppConfig.baseURL
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmedBaseURL.isEmpty else {
            return URL(string: rawValue)
        }

        return URL(string: trimmedBaseURL + rawValue)
    }

    private func conversationId(from url: URL) -> String? {
        let pathComponents = url.path.split(separator: "/")
        if let index = pathComponents.firstIndex(of: "conversations"), pathComponents.indices.contains(index + 1) {
            return String(pathComponents[index + 1])
        }

        return nil
    }

    private func conversationDestination(from url: URL) -> ConversationDestination? {
        guard let conversationId = conversationId(from: url) else {
            return nil
        }

        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)

        return ConversationDestination(
            id: conversationId,
            runId: components?.queryItems?.first(where: { $0.name == "runId" })?.value,
            approvalRequestId: components?.queryItems?.first(where: { $0.name == "approvalRequestId" })?.value
        )
    }
}
