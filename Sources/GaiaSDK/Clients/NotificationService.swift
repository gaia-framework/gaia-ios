import Foundation

public final class NotificationService: Sendable {
    private let apiClient: GaiaClient

    public init(apiClient: GaiaClient) {
        self.apiClient = apiClient
    }

    public var apiRoot: String { apiClient.apiRoot }

    public func notifyVideoResult(mediaId: String?, preview: String) async throws {
        var action = ["type": "open_url", "label": "Open library", "href": "/library"]
        var payload: [String: JSONValue] = [
            "type": .string(mediaId == nil ? "media.video_failed" : "media.video_saved"),
            "title": .string(mediaId == nil ? "Video generation needs attention" : "Video saved"),
            "preview": .string(String(preview.prefix(160)))
        ]
        if let mediaId {
            var destination = URLComponents()
            destination.path = "/library"
            destination.queryItems = [URLQueryItem(name: "video", value: mediaId)]
            action["href"] = destination.string
            action["label"] = "View video"
            payload["sourceId"] = .string(mediaId)
            payload["sourceType"] = .string("media")
        }
        payload["action"] = .object(action.mapValues(JSONValue.string))
        try await apiClient.requestVoid("/notifications", method: .POST, payload: payload)
    }

    public func getPushConfig() async throws -> NotificationPushConfig {
        return try await apiClient.requestJSON("/notifications/push/config")
    }

    public func listPushEndpoints() async throws -> [NotificationPushEndpoint] {
        let response: NotificationPushEndpointsResponse = try await apiClient.requestJSON(
            "/notifications/push/endpoints")
        return response.endpoints
    }

    public func registerPushEndpoint(_ request: RegisterPushEndpointRequest) async throws -> NotificationPushEndpoint {
        return try await apiClient.requestJSON("/notifications/push/endpoints", method: .POST, payload: request)
    }

    public func unregisterPushEndpoint(endpointId: String) async throws {
        _ = try await apiClient.request("/notifications/push/endpoints/\(endpointId)", method: .DELETE)
    }

    public func unregisterPushEndpoint(provider: String, deviceId: String) async throws -> Int {
        let response: UnregisterPushEndpointResponse = try await apiClient.requestJSON(
            "/notifications/push/endpoints/unregister",
            method: .POST,
            payload: UnregisterPushEndpointRequest(provider: provider, deviceId: deviceId)
        )
        return response.deletedCount
    }

    public func getNotificationPreferences() async throws -> NotificationPreferences {
        return try await apiClient.requestJSON("/notifications/preferences")
    }

    public func updateNotificationPreferences(_ request: UpdateNotificationPreferencesRequest) async throws
        -> NotificationPreferences
    {
        return try await apiClient.requestJSON("/notifications/preferences", method: .PATCH, payload: request)
    }

    public func listNotifications(includeArchived: Bool = false, limit: Int = 25) async throws
        -> NotificationListResponse
    {
        return try await apiClient.requestJSON(
            "/notifications",
            queryItems: [
                URLQueryItem(name: "includeArchived", value: String(includeArchived)),
                URLQueryItem(name: "limit", value: String(limit)),
            ]
        )
    }

    public func markNotificationRead(_ notificationId: String) async throws -> AppNotification {
        try await postAction(notificationId: notificationId, action: "read")
    }

    public func markAllNotificationsRead() async throws -> MarkAllNotificationsReadResponse {
        try await apiClient.requestJSON(
            "/notifications/read-all",
            method: .POST,
            payload: EmptyNotificationRequest()
        )
    }

    public func markNotificationUnread(_ notificationId: String) async throws -> AppNotification {
        try await postAction(notificationId: notificationId, action: "unread")
    }

    public func archiveNotification(_ notificationId: String) async throws -> AppNotification {
        try await postAction(notificationId: notificationId, action: "archive")
    }

    public func deleteNotification(_ notificationId: String) async throws {
        _ = try await apiClient.request("/notifications/\(notificationId)", method: .DELETE)
    }

    private func postAction(notificationId: String, action: String) async throws -> AppNotification {
        return try await apiClient.requestJSON(
            "/notifications/\(notificationId)/\(action)",
            method: .POST,
            payload: EmptyNotificationRequest()
        )
    }
}

private struct NotificationPushEndpointsResponse: Codable {
    let endpoints: [NotificationPushEndpoint]
}

private struct UnregisterPushEndpointRequest: Codable {
    let provider: String
    let deviceId: String
}

private struct UnregisterPushEndpointResponse: Codable {
    let deletedCount: Int
}

private struct EmptyNotificationRequest: Codable {}
