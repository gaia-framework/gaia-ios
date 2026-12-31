import Foundation

public final class ConnectedDeviceService: Sendable {
    private let apiClient: GaiaClient

    public init(apiClient: GaiaClient) {
        self.apiClient = apiClient
    }

    public func listRuntimeCatalog() async throws -> [ConnectedDeviceRuntime] {
        let response: ConnectedDeviceRuntimeResponse = try await apiClient.requestJSON(GaiaOperation.listDeviceRuntimes.path)
        return response.runtimes
    }

    public func createEnrollment(_ payload: CreateDeviceEnrollmentRequest) async throws
        -> CreateDeviceEnrollmentResponse
    {
        try await apiClient.requestJSON("/connected-devices/enrollments", method: .POST, payload: payload)
    }

    public func listDevices() async throws -> [ConnectedDevice] {
        let response: ConnectedDevicesResponse = try await apiClient.requestJSON("/connected-devices")
        return response.devices
    }

    public var backendApiURL: String {
        apiClient.apiRoot
    }

    public func getDevice(_ deviceId: String) async throws -> ConnectedDevice {
        try await apiClient.requestJSON("/connected-devices/\(deviceId.urlPathEncoded)")
    }

    public func listEnrollments(limit: Int? = nil, offset: Int? = nil, status: String? = nil) async throws
        -> [ConnectedDeviceEnrollment]
    {
        var queryItems: [URLQueryItem] = []
        if let limit {
            queryItems.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        if let offset {
            queryItems.append(URLQueryItem(name: "offset", value: String(offset)))
        }
        if let status, !status.isEmpty {
            queryItems.append(URLQueryItem(name: "status", value: status))
        }

        let response: ConnectedDeviceEnrollmentsResponse = try await apiClient.requestJSON(
            "/connected-devices/enrollments",
            queryItems: queryItems
        )
        return response.enrollments
    }

    public func listEvents(deviceId: String, limit: Int? = nil, offset: Int? = nil, eventType: String? = nil)
        async throws -> [ConnectedDeviceEvent]
    {
        let response: ConnectedDeviceEventsResponse = try await apiClient.requestJSON(
            "/connected-devices/\(deviceId.urlPathEncoded)/events",
            queryItems: eventQueryItems(limit: limit, offset: offset, eventType: eventType)
        )
        return response.events
    }

    public func listFleetEvents(
        deviceId: String? = nil,
        eventType: String? = nil,
        severity: String? = nil,
        hasMedia: Bool? = nil,
        limit: Int? = nil,
        offset: Int? = nil
    ) async throws -> [ConnectedDeviceEvent] {
        var queryItems = eventQueryItems(limit: limit, offset: offset, eventType: eventType)
        if let deviceId, !deviceId.isEmpty {
            queryItems.append(URLQueryItem(name: "deviceId", value: deviceId))
        }
        if let severity, !severity.isEmpty {
            queryItems.append(URLQueryItem(name: "severity", value: severity))
        }
        if let hasMedia {
            queryItems.append(URLQueryItem(name: "hasMedia", value: String(hasMedia)))
        }

        let response: ConnectedDeviceEventsResponse = try await apiClient.requestJSON(
            "/connected-devices/events",
            queryItems: queryItems
        )
        return response.events
    }

    public func listCommands(
        deviceId: String? = nil,
        status: String? = nil,
        action: String? = nil,
        runtimeKind: String? = nil,
        limit: Int? = nil,
        offset: Int? = nil
    ) async throws -> [ConnectedDeviceCommandHistoryItem] {
        let response: ConnectedDeviceCommandsResponse = try await apiClient.requestJSON(
            "/connected-devices/commands",
            queryItems: commandQueryItems(
                deviceId: deviceId,
                status: status,
                action: action,
                runtimeKind: runtimeKind,
                limit: limit,
                offset: offset
            )
        )
        return response.commands
    }

    public func listDeviceCommands(
        deviceId: String,
        status: String? = nil,
        action: String? = nil,
        runtimeKind: String? = nil,
        limit: Int? = nil,
        offset: Int? = nil
    ) async throws -> [ConnectedDeviceCommandHistoryItem] {
        let response: ConnectedDeviceCommandsResponse = try await apiClient.requestJSON(
            "/connected-devices/\(deviceId.urlPathEncoded)/commands",
            queryItems: commandQueryItems(
                deviceId: nil,
                status: status,
                action: action,
                runtimeKind: runtimeKind,
                limit: limit,
                offset: offset
            )
        )
        return response.commands
    }

    public func listEventRules(
        deviceId: String? = nil,
        eventType: String? = nil,
        enabled: Bool? = nil,
        limit: Int? = nil,
        offset: Int? = nil
    ) async throws -> [ConnectedDeviceEventRule] {
        var queryItems: [URLQueryItem] = []
        if let deviceId, !deviceId.isEmpty {
            queryItems.append(URLQueryItem(name: "deviceId", value: deviceId))
        }
        if let eventType, !eventType.isEmpty {
            queryItems.append(URLQueryItem(name: "eventType", value: eventType))
        }
        if let enabled {
            queryItems.append(URLQueryItem(name: "enabled", value: String(enabled)))
        }
        if let limit {
            queryItems.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        if let offset {
            queryItems.append(URLQueryItem(name: "offset", value: String(offset)))
        }

        let response: ConnectedDeviceEventRulesResponse = try await apiClient.requestJSON(
            "/connected-devices/event-rules",
            queryItems: queryItems
        )
        return response.rules
    }

    public func createEventRule(_ request: CreateConnectedDeviceEventRuleRequest) async throws
        -> ConnectedDeviceEventRule
    {
        let response: ConnectedDeviceEventRuleResponse = try await apiClient.requestJSON(
            "/connected-devices/event-rules",
            method: .POST,
            payload: request
        )
        return response.rule
    }

    public func updateEventRule(ruleId: String, _ request: UpdateConnectedDeviceEventRuleRequest) async throws
        -> ConnectedDeviceEventRule
    {
        let response: ConnectedDeviceEventRuleResponse = try await apiClient.requestJSON(
            "/connected-devices/event-rules/\(ruleId.urlPathEncoded)",
            method: .PATCH,
            payload: request
        )
        return response.rule
    }

    public func deleteEventRule(_ ruleId: String) async throws {
        _ = try await apiClient.request(
            "/connected-devices/event-rules/\(ruleId.urlPathEncoded)",
            method: .DELETE
        )
    }

    public func revokeEnrollment(_ enrollmentId: String) async throws -> ConnectedDeviceEnrollment {
        let response: ConnectedDeviceEnrollmentResponse = try await apiClient.requestJSON(
            "/connected-devices/enrollments/\(enrollmentId.urlPathEncoded)/revoke",
            method: .POST,
            payload: EmptyConnectedDeviceRequest()
        )
        return response.enrollment
    }

    public func disconnectDevice(_ deviceId: String) async throws -> ConnectedDevice {
        try await apiClient.requestJSON(
            "/connected-devices/\(deviceId.urlPathEncoded)/disconnect",
            method: .POST,
            payload: EmptyConnectedDeviceRequest()
        )
    }

    public func rotateDeviceCredential(_ deviceId: String) async throws -> RotateConnectedDeviceCredentialResponse {
        try await apiClient.requestJSON(
            "/connected-devices/\(deviceId.urlPathEncoded)/credentials/rotate",
            method: .POST,
            payload: EmptyConnectedDeviceRequest()
        )
    }

    public func revokeDevice(_ deviceId: String) async throws -> ConnectedDevice {
        try await apiClient.requestJSON(
            "/connected-devices/\(deviceId.urlPathEncoded)/revoke",
            method: .POST,
            payload: EmptyConnectedDeviceRequest()
        )
    }

    public func deleteDevice(_ deviceId: String) async throws {
        _ = try await apiClient.request(
            "/connected-devices/\(deviceId.urlPathEncoded)",
            method: .DELETE
        )
    }

    public func listConnections(deviceId: String) async throws -> [ConnectedDeviceConnection] {
        let response: ConnectedDeviceConnectionsResponse = try await apiClient.requestJSON(
            "/connected-devices/\(deviceId.urlPathEncoded)/connections"
        )
        return response.connections
    }

    public func listAudit(deviceId: String) async throws -> [ConnectedDeviceActionAudit] {
        let response: ConnectedDeviceAuditResponse = try await apiClient.requestJSON(
            "/connected-devices/\(deviceId.urlPathEncoded)/audit"
        )
        return response.audit
    }

    private func eventQueryItems(limit: Int?, offset: Int?, eventType: String?) -> [URLQueryItem] {
        var queryItems: [URLQueryItem] = []
        if let limit {
            queryItems.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        if let offset {
            queryItems.append(URLQueryItem(name: "offset", value: String(offset)))
        }
        if let eventType, !eventType.isEmpty {
            queryItems.append(URLQueryItem(name: "eventType", value: eventType))
        }
        return queryItems
    }

    private func commandQueryItems(
        deviceId: String?,
        status: String?,
        action: String?,
        runtimeKind: String?,
        limit: Int?,
        offset: Int?
    ) -> [URLQueryItem] {
        var queryItems: [URLQueryItem] = []
        if let deviceId, !deviceId.isEmpty {
            queryItems.append(URLQueryItem(name: "deviceId", value: deviceId))
        }
        if let status, !status.isEmpty {
            queryItems.append(URLQueryItem(name: "status", value: status))
        }
        if let action, !action.isEmpty {
            queryItems.append(URLQueryItem(name: "action", value: action))
        }
        if let runtimeKind, !runtimeKind.isEmpty {
            queryItems.append(URLQueryItem(name: "runtimeKind", value: runtimeKind))
        }
        if let limit {
            queryItems.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        if let offset {
            queryItems.append(URLQueryItem(name: "offset", value: String(offset)))
        }
        return queryItems
    }
}

private struct EmptyConnectedDeviceRequest: Codable {}

extension String {
    fileprivate var urlPathEncoded: String {
        var allowedCharacters = CharacterSet.urlPathAllowed
        allowedCharacters.remove(charactersIn: "/?#[]@!$&'()*+,;=")
        return addingPercentEncoding(withAllowedCharacters: allowedCharacters) ?? self
    }
}
