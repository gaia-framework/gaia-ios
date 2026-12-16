import GaiaSDK
import Foundation
import UIKit
import UserNotifications

@MainActor
final class PushNotificationManager: ObservableObject {
    static let shared = PushNotificationManager()
    nonisolated static let notificationIdUserInfoKey = "notificationId"
    nonisolated static let notificationURLUserInfoKey = "url"
    nonisolated static let activeConversationIdDefaultsKey = "push.activeConversationId"

    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    @Published private(set) var deviceTokenHex: String?
    @Published private(set) var lastErrorMessage: String?

    private let deviceIdKey = "apns.installationId"
    enum Availability { case loading, available, unavailable, failed }
    @Published private(set) var availability: Availability = .loading
    private weak var service: NotificationService?
    private var wantsPush = false
    private var registeredToken: String?
    private var endpointWork: Task<Void, Never>?
    private var revision = UUID()


    var installationId: String {
        if let existing = UserDefaults.standard.string(forKey: deviceIdKey) {
            return existing
        }

        let next = UUID().uuidString
        UserDefaults.standard.set(next, forKey: deviceIdKey)
        return next
    }

    // Development-signed Release builds also use sandbox. App Store builds have no embedded profile.
    static let deviceEnvironment: String? = {
#if targetEnvironment(simulator)
        return "sandbox"
#else
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") else {
            return "production"
        }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return environment(inProvisioningProfile: data)
#endif
    }()

    static func environment(inProvisioningProfile data: Data) -> String? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let profile = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound],
                                                                       format: nil) as? [String: Any],
              let entitlements = profile["Entitlements"] as? [String: Any] else { return nil }
        switch entitlements["aps-environment"] as? String {
        case "development": return "sandbox"
        case "production": return "production"
        default: return nil
        }
    }

    func configure() {
        UNUserNotificationCenter.current().delegate = AppNotificationDelegate.shared
    }

    func bind(_ newService: NotificationService?) {
        revision = UUID()
        service = newService
        registeredToken = nil
        wantsPush = false
        lastErrorMessage = nil
        availability = .loading
    }

    func apply(_ config: NotificationPushConfig.APNSConfig?, for source: NotificationService) {
        guard source === service else { return }
        let matches = config?.supports(team: Bundle.main.object(forInfoDictionaryKey: "GAIA_SIGNING_TEAM") as? String,
                                       topic: Bundle.main.bundleIdentifier, deviceEnvironment: Self.deviceEnvironment)
        availability = matches.map { $0 ? .available : .unavailable } ?? .failed
        if availability != .available {
            revision = UUID()
            wantsPush = false
            registeredToken = nil
        }
    }

    func ensureAuthorizedForRemoteNotifications() async -> Bool {
        guard availability == .available else { return false }
        let expected = revision
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard expected == revision else { return false }
        authorizationStatus = settings.authorizationStatus
        print("[PushNotificationManager] ensureAuthorized currentStatus=\(settings.authorizationStatus.rawValue)")

        if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
            if deviceTokenHex == nil {
                print("[PushNotificationManager] ensureAuthorized already granted, registering with APNs")
                UIApplication.shared.registerForRemoteNotifications()
            } else {
                print("[PushNotificationManager] ensureAuthorized already granted and APNs token is already available")
            }
            return true
        }

        do {
            let granted = try await center.requestAuthorization(options: [.alert, .badge, .sound])
            let refreshedSettings = await center.notificationSettings()
            guard expected == revision else { return false }
            authorizationStatus = refreshedSettings.authorizationStatus
            print("[PushNotificationManager] ensureAuthorized promptResult granted=\(granted) refreshedStatus=\(refreshedSettings.authorizationStatus.rawValue)")

            if granted {
                print("[PushNotificationManager] ensureAuthorized prompt granted, registering with APNs")
                UIApplication.shared.registerForRemoteNotifications()
            }

            return granted
        } catch {
            guard expected == revision else { return false }
            lastErrorMessage = error.localizedDescription
            print("[PushNotificationManager] ensureAuthorized failed error=\(error.localizedDescription)")
            return false
        }
    }

    func refreshAuthorizationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorizationStatus = settings.authorizationStatus
    }

    func handleDeviceToken(_ deviceToken: Data) {
        let nextDeviceTokenHex = deviceToken.map { String(format: "%02x", $0) }.joined()
        deviceTokenHex = nextDeviceTokenHex
        lastErrorMessage = nil
        if wantsPush, let service { Task { await syncEndpoint(for: service) } }
    }

    func handleRegistrationFailure(_ error: Error) {
        lastErrorMessage = error.localizedDescription
        print("[PushNotificationManager] APNs registration failed error=\(error.localizedDescription)")
    }

    func setActiveConversation(_ conversationId: String?) {
        if let conversationId, !conversationId.isEmpty {
            UserDefaults.standard.set(conversationId, forKey: Self.activeConversationIdDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.activeConversationIdDefaultsKey)
        }
    }

    func syncIfNeeded(notificationService: NotificationService, preferences: NotificationPreferences?) async {
        guard notificationService === service, availability == .available, let preferences else { return }
        wantsPush = preferences.categories.values.contains { $0.push }
        if wantsPush {
            guard await ensureAuthorizedForRemoteNotifications() else { return }
        }
        await syncEndpoint(for: notificationService)
    }

    private func syncEndpoint(for source: NotificationService) async {
        let previous = endpointWork
        let expected = revision
        let work = Task {
            await previous?.value
            guard expected == revision, source === service, availability == .available else { return }
            do {
                if !wantsPush {
                    try await removeEnrollment(from: source)
                    if expected == revision { registeredToken = nil }
                    return
                }
                guard let token = deviceTokenHex, token != registeredToken else { return }
                // A lost response can still leave an endpoint on this server.
                UserDefaults.standard.set(true, forKey: enrollmentKey(for: source))
                _ = try await source.registerPushEndpoint(RegisterPushEndpointRequest(
                    provider: "apns", deviceType: "ios", deviceId: installationId, address: token,
                    subscription: ["bundleId": .string(Bundle.main.bundleIdentifier ?? "")],
                    userAgent: "Gaia-iOS",
                    metadata: ["authorizationStatus": .string(String(describing: authorizationStatus))]
                ))
                if expected == revision { registeredToken = token }
            } catch {
                if expected == revision { lastErrorMessage = error.localizedDescription }
            }
        }
        endpointWork = work
        await work.value
    }

    private func enrollmentKey(for source: NotificationService) -> String {
        "apns.registered.\(source.apiRoot)"
    }

    private func hasEnrollment(on source: NotificationService) -> Bool {
        UserDefaults.standard.bool(forKey: enrollmentKey(for: source))
    }

    private func removeEnrollment(from source: NotificationService) async throws {
        _ = try await source.unregisterPushEndpoint(provider: "apns", deviceId: installationId)
        UserDefaults.standard.removeObject(forKey: enrollmentKey(for: source))
    }

    /// Finish any posted registration before removing this device from the old account.
    func disconnect(from source: NotificationService) async {
        guard source === service else { return }
        let shouldUnregister = availability == .available || hasEnrollment(on: source)
        let previous = endpointWork
        bind(nil)
        guard shouldUnregister else { return }
        await previous?.value
        try? await removeEnrollment(from: source)
    }

}

extension Notification.Name {
    static let gaiaPushNotificationReceived = Notification.Name("gaia.push.notification.received")
    static let gaiaPushNotificationOpened = Notification.Name("gaia.push.notification.opened")
}

extension AppRouter {
    /// Validate the authenticated inbox action independently of the lock-screen hint.
    nonisolated static func activityTarget(_ notice: AppNotification, frontend: URL?) -> PrivateDestination? {
        guard notice.type == "activity.updated", !notice.archived, UUID(uuidString: notice.id) != nil,
              let action = notice.action, action.type == "open_activity",
              let id = action.targetId, UUID(uuidString: id) != nil,
              let target = activityTarget(id: id, href: action.href, frontend: frontend) else { return nil }
        if let detail = action.data?["assignmentId"], detail.stringValue != id { return nil }
        return target
    }
}

/// An APNs tap can precede the first scene. Retain only one short-lived,
/// validated destination in memory, bound to the server and account at receipt.
final class InsightPushHandoff: @unchecked Sendable {
    static let shared = InsightPushHandoff()
    static let key = "gaia.insight.tap"
    private let lock = NSLock()
    private var pending: (target: AppRouter.InsightDestination, expires: ContinuousClock.Instant)?

    func capture(_ info: [AnyHashable: Any], frontend: URL?,
                 now: ContinuousClock.Instant = .now) -> UUID? {
        guard let link = info[PushNotificationManager.notificationURLUserInfoKey] as? String,
              let id = info[PushNotificationManager.notificationIdUserInfoKey] as? String,
              !id.isEmpty, id.utf8.count <= 128,
              var target = AppRouter.insightDestination(link, frontend: frontend)
                  ?? AppRouter.activityDestination(link, frontend: frontend) else { return nil }
        target.pushNotificationID = id
        lock.withLock { pending = (target, now.advanced(by: .seconds(120))) }
        return target.request
    }

    func take(_ request: UUID? = nil, now: ContinuousClock.Instant = .now) -> AppRouter.InsightDestination? {
        lock.withLock {
            guard let value = pending, request == nil || request == value.target.request else { return nil }
            pending = nil
            return now < value.expires ? value.target : nil
        }
    }
}

final class AppNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AppNotificationDelegate()

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let normalizedUserInfo = Self.normalizedUserInfo(from: notification.request.content.userInfo)
        guard !normalizedUserInfo.isEmpty else { completionHandler([]); return }
        NotificationCenter.default.post(name: .gaiaPushNotificationReceived, object: nil, userInfo: normalizedUserInfo)

        if shouldSuppressForegroundPresentation(for: normalizedUserInfo) {
            completionHandler([])
        } else {
            completionHandler([.banner, .badge, .sound, .list])
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        defer { completionHandler() }
        guard response.actionIdentifier != UNNotificationDismissActionIdentifier else { return }
        var info = Self.normalizedUserInfo(from: response.notification.request.content.userInfo)
        guard !info.isEmpty else { return }
        info.removeValue(forKey: InsightPushHandoff.key)
        if let link = info[PushNotificationManager.notificationURLUserInfoKey] as? String,
           AppRouter.isInsightLink(link) || AppRouter.isActivityLink(link) {
            guard let request = InsightPushHandoff.shared.capture(info, frontend: ServerProfile.current?.frontend)
            else { return }
            info[InsightPushHandoff.key] = request
        }
        NotificationCenter.default.post(name: .gaiaPushNotificationOpened, object: nil, userInfo: info)
    }

    nonisolated static func normalizedUserInfo(from userInfo: [AnyHashable: Any]) -> [AnyHashable: Any] {
        let payload = userInfo["data"] as? [AnyHashable: Any]
        let fields = payload ?? userInfo
        let kind = fields["notificationType"] as? String
        let outerKind = userInfo["notificationType"] as? String
        if kind?.hasPrefix("activity.") == true || outerKind?.hasPrefix("activity.") == true ||
            isActivityURL(fields) || isActivityURL(userInfo) {
            // An incomplete or conflicting envelope must never fall through to generic chat routing.
            guard userInfo["data"] == nil || payload != nil, kind == "activity.updated",
                  let id = fields["notificationId"] as? String, UUID(uuidString: id) != nil,
                  let link = fields["url"] as? String, validAssignmentLink(link) else { return [:] }
            for key in ["notificationType", "notificationId", "url"] where userInfo[key] != nil {
                guard let outer = userInfo[key] as? String, outer == fields[key] as? String else { return [:] }
            }
            return [PushNotificationManager.notificationIdUserInfoKey: id,
                    PushNotificationManager.notificationURLUserInfoKey: link]
        }
        var normalizedUserInfo: [AnyHashable: Any] = userInfo

        if let payload {
            if let notificationId = payload[PushNotificationManager.notificationIdUserInfoKey] {
                normalizedUserInfo[PushNotificationManager.notificationIdUserInfoKey] = notificationId
            }

            if let url = payload[PushNotificationManager.notificationURLUserInfoKey] {
                normalizedUserInfo[PushNotificationManager.notificationURLUserInfoKey] = url
            }
        }

        return normalizedUserInfo
    }

    private nonisolated static func validAssignmentLink(_ link: String) -> Bool {
        // The provider sends a relative path. An absolute link also needs to match the active deployment.
        let prefix = "/activity/"
        if link.hasPrefix(prefix) { return UUID(uuidString: String(link.dropFirst(prefix.count))) != nil }
        guard let destination = AppRouter.activityDestination(link, frontend: ServerProfile.current?.frontend),
              let id = destination.id else { return false }
        return UUID(uuidString: id) != nil
    }

    private nonisolated static func isActivityURL(_ fields: [AnyHashable: Any]) -> Bool {
        guard let link = fields[PushNotificationManager.notificationURLUserInfoKey] as? String else { return false }
        return AppRouter.isActivityLink(link)
    }

    private func shouldSuppressForegroundPresentation(for userInfo: [AnyHashable: Any]) -> Bool {
        guard let activeConversationId = UserDefaults.standard.string(forKey: PushNotificationManager.activeConversationIdDefaultsKey) else {
            return false
        }
        // The presence marker doesn't prove the active chat or call is eligible for interruption.
        if let link = userInfo[PushNotificationManager.notificationURLUserInfoKey] as? String,
           AppRouter.insightDestination(link, frontend: ServerProfile.current?.frontend) != nil ||
           AppRouter.activityDestination(link, frontend: ServerProfile.current?.frontend) != nil { return true }
        return activeConversationId == conversationId(from: userInfo)
    }

    private func conversationId(from userInfo: [AnyHashable: Any]) -> String? {
        guard let rawURL = userInfo[PushNotificationManager.notificationURLUserInfoKey] as? String else {
            return nil
        }

        if let url = URL(string: rawURL), let conversationId = conversationId(from: url) {
            return conversationId
        }

        let trimmedPath = rawURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let pathComponents = trimmedPath.split(separator: "/")
        if let index = pathComponents.firstIndex(of: "conversations"), pathComponents.indices.contains(index + 1) {
            return String(pathComponents[index + 1])
        }

        return nil
    }

    private func conversationId(from url: URL) -> String? {
        let pathComponents = url.path.split(separator: "/")
        if let index = pathComponents.firstIndex(of: "conversations"), pathComponents.indices.contains(index + 1) {
            return String(pathComponents[index + 1])
        }

        return nil
    }
}
