import Foundation

public struct ConnectedDevicePermissions: Codable, Equatable, Sendable {
    public let read: Bool?
    public let write: Bool?
    public let shell: Bool?
    public let gui: Bool?

    public var allowedKeys: [String] {
        [
            ("read", read),
            ("write", write),
            ("shell", shell),
            ("gui", gui),
        ].compactMap { key, value in
            value == false ? nil : key
        }
    }

    public init(read: Bool?, write: Bool?, shell: Bool?, gui: Bool?) {
        self.read = read
        self.write = write
        self.shell = shell
        self.gui = gui
    }
}

public struct ConnectedDeviceClientMetadata: Codable, Equatable, Sendable {
    public let kind: String?
    public let version: String?

    public init(kind: String?, version: String?) {
        self.kind = kind
        self.version = version
    }
}

public struct ConnectedDeviceConnection: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let deviceId: String?
    public let sessionId: String
    public let runtimeKind: String
    public let status: String
    public let label: String?
    public let conversationId: String?
    public let connectedAt: String?
    public let disconnectedAt: String?
    public let expiresAt: String?
    public let lastHeartbeatAt: String?
    public let allowedRoots: [String]
    public let workingDirectory: String?
    public let permissions: ConnectedDevicePermissions
    public let supportedActions: [String]?
    public let actionDescriptors: [DeviceActionDescriptor]?
    public let actionAvailability: [ConnectedDeviceActionAvailability]?
    public let supportedEvents: [String]?
    public let eventDescriptors: [DeviceEventDescriptor]?
    public let capabilitySnapshotVersion: Int?
    public let capabilitySnapshotCorrelationId: String?
    public let capabilitySnapshotAcceptedAt: String?
    public let metadata: ConnectedDeviceConnectionMetadata?
    public var transport: String?
    public var realtimeMediaSources: [RealtimeMediaSource]?
    public let createdAt: String
    public let updatedAt: String

    public init(
        id: String,
        deviceId: String?,
        sessionId: String,
        runtimeKind: String,
        status: String,
        label: String?,
        conversationId: String?,
        connectedAt: String?,
        disconnectedAt: String?,
        expiresAt: String?,
        lastHeartbeatAt: String?,
        allowedRoots: [String],
        workingDirectory: String?,
        permissions: ConnectedDevicePermissions,
        supportedActions: [String]?,
        actionDescriptors: [DeviceActionDescriptor]?,
        actionAvailability: [ConnectedDeviceActionAvailability]?,
        supportedEvents: [String]?,
        eventDescriptors: [DeviceEventDescriptor]?,
        capabilitySnapshotVersion: Int?,
        capabilitySnapshotCorrelationId: String?,
        capabilitySnapshotAcceptedAt: String?,
        metadata: ConnectedDeviceConnectionMetadata?,
        transport: String? = nil,
        realtimeMediaSources: [RealtimeMediaSource]? = nil,
        createdAt: String,
        updatedAt: String
    ) {
        self.id = id
        self.deviceId = deviceId
        self.sessionId = sessionId
        self.runtimeKind = runtimeKind
        self.status = status
        self.label = label
        self.conversationId = conversationId
        self.connectedAt = connectedAt
        self.disconnectedAt = disconnectedAt
        self.expiresAt = expiresAt
        self.lastHeartbeatAt = lastHeartbeatAt
        self.allowedRoots = allowedRoots
        self.workingDirectory = workingDirectory
        self.permissions = permissions
        self.supportedActions = supportedActions
        self.actionDescriptors = actionDescriptors
        self.actionAvailability = actionAvailability
        self.supportedEvents = supportedEvents
        self.eventDescriptors = eventDescriptors
        self.capabilitySnapshotVersion = capabilitySnapshotVersion
        self.capabilitySnapshotCorrelationId = capabilitySnapshotCorrelationId
        self.capabilitySnapshotAcceptedAt = capabilitySnapshotAcceptedAt
        self.metadata = metadata
        self.transport = transport
        self.realtimeMediaSources = realtimeMediaSources
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct ConnectedDeviceConnectionMetadata: Codable, Equatable, Sendable {
    public let deviceName: String?
    public let platform: String?
    public let client: ConnectedDeviceClientMetadata?
    public var runtime: ConnectedDeviceRuntimeMetadata?
    public var eventDeliveryHealth: ConnectedDeviceDeliveryHealth?
    public var realtimeMediaSources: [RealtimeMediaSource]?

    public init(
        deviceName: String?,
        platform: String?,
        client: ConnectedDeviceClientMetadata?,
        runtime: ConnectedDeviceRuntimeMetadata? = nil,
        eventDeliveryHealth: ConnectedDeviceDeliveryHealth? = nil,
        realtimeMediaSources: [RealtimeMediaSource]? = nil
    ) {
        self.deviceName = deviceName
        self.platform = platform
        self.client = client
        self.runtime = runtime
        self.eventDeliveryHealth = eventDeliveryHealth
        self.realtimeMediaSources = realtimeMediaSources
    }
}

public struct ConnectedDeviceHealthIssue: Codable, Equatable, Sendable {
    public let eventType: String
    public let severity: String
    public let occurredAt: String
    public let receivedAt: String

    public init(eventType: String, severity: String, occurredAt: String, receivedAt: String) {
        self.eventType = eventType
        self.severity = severity
        self.occurredAt = occurredAt
        self.receivedAt = receivedAt
    }
}

public struct ConnectedDeviceHealthSummary: Codable, Equatable, Sendable {
    public let status: String
    public let lastSeenAt: String?
    public let lastHeartbeatAt: String?
    public let lastEventAt: String?
    public let lastIssue: ConnectedDeviceHealthIssue?
    public let activeConnectionCount: Int
    public let recentReconnectCount: Int
    public var artifactPendingCount: Int?
    public var artifactPendingBytes: Int?
    public var artifactOldestPendingAgeMs: Double?

    public init(
        status: String,
        lastSeenAt: String?,
        lastHeartbeatAt: String?,
        lastEventAt: String?,
        lastIssue: ConnectedDeviceHealthIssue?,
        activeConnectionCount: Int,
        recentReconnectCount: Int,
        artifactPendingCount: Int? = nil,
        artifactPendingBytes: Int? = nil,
        artifactOldestPendingAgeMs: Double? = nil
    ) {
        self.status = status
        self.lastSeenAt = lastSeenAt
        self.lastHeartbeatAt = lastHeartbeatAt
        self.lastEventAt = lastEventAt
        self.lastIssue = lastIssue
        self.activeConnectionCount = activeConnectionCount
        self.recentReconnectCount = recentReconnectCount
        self.artifactPendingCount = artifactPendingCount
        self.artifactPendingBytes = artifactPendingBytes
        self.artifactOldestPendingAgeMs = artifactOldestPendingAgeMs
    }
}

public struct ConnectedDevice: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String?
    public let deviceName: String?
    public let platform: String?
    public let runtimeKind: String
    public let identityMode: String?
    public let transport: String?
    public let physicalLink: String?
    public let parentDeviceId: String?
    public let gatewayDeviceId: String?
    public let clientKind: String?
    public let clientVersion: String?
    public let status: String
    public let trusted: Bool
    public let components: [ConnectedDeviceComponent]?
    public let supportedActions: [String]?
    public let actionDescriptors: [DeviceActionDescriptor]?
    public let actionAvailability: [ConnectedDeviceActionAvailability]?
    public let supportedEvents: [String]?
    public let eventDescriptors: [DeviceEventDescriptor]?
    public let capabilitySnapshotVersion: Int?
    public let capabilitySnapshotCorrelationId: String?
    public let capabilitySnapshotAcceptedAt: String?
    public let capabilitySnapshotConnectionId: String?
    public let revokedAt: String?
    public let defaultAllowedRoots: [String]?
    public let defaultWorkingDirectory: String?
    public let defaultPermissions: ConnectedDevicePermissions
    public let firstSeenAt: String
    public let lastSeenAt: String?
    public let createdAt: String
    public let updatedAt: String
    public let latestConnection: ConnectedDeviceConnection?
    public let health: ConnectedDeviceHealthSummary?
    public var deviceKind: String?
    public var mqttProvider: String?
    public var realtimeMediaSources: [RealtimeMediaSource]?

    public var mediaSources: [RealtimeMediaSource] {
        realtimeMediaSources ?? latestConnection?.realtimeMediaSources ?? latestConnection?.metadata?
            .realtimeMediaSources ?? []
    }
    public var fleetName: String { label ?? deviceName ?? id }

    public init(
        id: String,
        label: String?,
        deviceName: String?,
        platform: String?,
        runtimeKind: String,
        identityMode: String?,
        transport: String?,
        physicalLink: String?,
        parentDeviceId: String?,
        gatewayDeviceId: String?,
        clientKind: String?,
        clientVersion: String?,
        status: String,
        trusted: Bool,
        components: [ConnectedDeviceComponent]?,
        supportedActions: [String]?,
        actionDescriptors: [DeviceActionDescriptor]?,
        actionAvailability: [ConnectedDeviceActionAvailability]?,
        supportedEvents: [String]?,
        eventDescriptors: [DeviceEventDescriptor]?,
        capabilitySnapshotVersion: Int?,
        capabilitySnapshotCorrelationId: String?,
        capabilitySnapshotAcceptedAt: String?,
        capabilitySnapshotConnectionId: String?,
        revokedAt: String?,
        defaultAllowedRoots: [String]?,
        defaultWorkingDirectory: String?,
        defaultPermissions: ConnectedDevicePermissions,
        firstSeenAt: String,
        lastSeenAt: String?,
        createdAt: String,
        updatedAt: String,
        latestConnection: ConnectedDeviceConnection?,
        health: ConnectedDeviceHealthSummary?,
        deviceKind: String? = nil,
        mqttProvider: String? = nil,
        realtimeMediaSources: [RealtimeMediaSource]? = nil
    ) {
        self.id = id
        self.label = label
        self.deviceName = deviceName
        self.platform = platform
        self.runtimeKind = runtimeKind
        self.identityMode = identityMode
        self.transport = transport
        self.physicalLink = physicalLink
        self.parentDeviceId = parentDeviceId
        self.gatewayDeviceId = gatewayDeviceId
        self.clientKind = clientKind
        self.clientVersion = clientVersion
        self.status = status
        self.trusted = trusted
        self.components = components
        self.supportedActions = supportedActions
        self.actionDescriptors = actionDescriptors
        self.actionAvailability = actionAvailability
        self.supportedEvents = supportedEvents
        self.eventDescriptors = eventDescriptors
        self.capabilitySnapshotVersion = capabilitySnapshotVersion
        self.capabilitySnapshotCorrelationId = capabilitySnapshotCorrelationId
        self.capabilitySnapshotAcceptedAt = capabilitySnapshotAcceptedAt
        self.capabilitySnapshotConnectionId = capabilitySnapshotConnectionId
        self.revokedAt = revokedAt
        self.defaultAllowedRoots = defaultAllowedRoots
        self.defaultWorkingDirectory = defaultWorkingDirectory
        self.defaultPermissions = defaultPermissions
        self.firstSeenAt = firstSeenAt
        self.lastSeenAt = lastSeenAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.latestConnection = latestConnection
        self.health = health
        self.deviceKind = deviceKind
        self.mqttProvider = mqttProvider
        self.realtimeMediaSources = realtimeMediaSources
    }
}

public struct ConnectedDeviceComponent: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let type: String?
    public let label: String?
    public let role: String?
    public let connection: String?
    public let status: String
    public let lastSeenAt: String?
    public let details: [String: JSONValue]?

    public init(
        id: String,
        type: String?,
        label: String?,
        role: String?,
        connection: String?,
        status: String,
        lastSeenAt: String?,
        details: [String: JSONValue]?
    ) {
        self.id = id
        self.type = type
        self.label = label
        self.role = role
        self.connection = connection
        self.status = status
        self.lastSeenAt = lastSeenAt
        self.details = details
    }
}

public struct ConnectedDeviceActionAvailability: Codable, Equatable, Sendable {
    public let action: String
    public let status: String
    public let componentId: String?
    public let reason: String?
    public let updatedAt: String?

    public init(action: String, status: String, componentId: String?, reason: String?, updatedAt: String?) {
        self.action = action
        self.status = status
        self.componentId = componentId
        self.reason = reason
        self.updatedAt = updatedAt
    }
}

public struct DeviceActionDescriptor: Codable, Equatable, Sendable {
    public let action: String?
    public let capability: String?
    public let capabilityLabel: String?
    public let label: String?
    public let kind: String?
    public let permissionCategory: String?
    public var parameters: [DeviceActionParameterDescriptor]?

    public init(
        action: String?,
        capability: String?,
        capabilityLabel: String?,
        label: String?,
        kind: String?,
        permissionCategory: String?,
        parameters: [DeviceActionParameterDescriptor]? = nil
    ) {
        self.action = action
        self.capability = capability
        self.capabilityLabel = capabilityLabel
        self.label = label
        self.kind = kind
        self.permissionCategory = permissionCategory
        self.parameters = parameters
    }
}

public struct DeviceEventDescriptor: Codable, Equatable, Sendable {
    public let event: String
    public let capability: String?
    public let capabilityLabel: String?
    public let label: String?
    public let description: String?
    public let severity: String?

    public init(
        event: String,
        capability: String?,
        capabilityLabel: String?,
        label: String?,
        description: String?,
        severity: String?
    ) {
        self.event = event
        self.capability = capability
        self.capabilityLabel = capabilityLabel
        self.label = label
        self.description = description
        self.severity = severity
    }
}

public struct ConnectedDeviceActionAudit: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let deviceId: String?
    public let connectionId: String?
    public let sessionId: String?
    public let runtimeKind: String
    public let action: String
    public let permissionCategory: String
    public let status: String
    public let requestedAt: String
    public let completedAt: String?
    public let targetSummary: String?
    public let error: String?

    public init(
        id: String,
        deviceId: String?,
        connectionId: String?,
        sessionId: String?,
        runtimeKind: String,
        action: String,
        permissionCategory: String,
        status: String,
        requestedAt: String,
        completedAt: String?,
        targetSummary: String?,
        error: String?
    ) {
        self.id = id
        self.deviceId = deviceId
        self.connectionId = connectionId
        self.sessionId = sessionId
        self.runtimeKind = runtimeKind
        self.action = action
        self.permissionCategory = permissionCategory
        self.status = status
        self.requestedAt = requestedAt
        self.completedAt = completedAt
        self.targetSummary = targetSummary
        self.error = error
    }
}

public struct ConnectedDeviceEvent: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let deviceId: String
    public let connectionId: String?
    public let sessionId: String
    public let eventType: String
    public let payload: JSONValue?
    public let severity: String
    public let occurredAt: String
    public let receivedAt: String

    public init(
        id: String,
        deviceId: String,
        connectionId: String?,
        sessionId: String,
        eventType: String,
        payload: JSONValue?,
        severity: String,
        occurredAt: String,
        receivedAt: String
    ) {
        self.id = id
        self.deviceId = deviceId
        self.connectionId = connectionId
        self.sessionId = sessionId
        self.eventType = eventType
        self.payload = payload
        self.severity = severity
        self.occurredAt = occurredAt
        self.receivedAt = receivedAt
    }
}

public struct ConnectedDeviceCommandHistoryItem: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let kind: String
    public let deviceId: String?
    public let deviceLabel: String?
    public let action: String
    public let status: String
    public let runtimeKind: String?
    public let transport: String?
    public let createdAt: String
    public let deliveredAt: String?
    public let completedAt: String?
    public let expiresAt: String?
    public let attemptCount: Int?
    public let errorSummary: String?
    public let resultSummary: String?
    public let actionAuditId: String?
    public let embeddedCommandId: String?

    public init(
        id: String,
        kind: String,
        deviceId: String?,
        deviceLabel: String?,
        action: String,
        status: String,
        runtimeKind: String?,
        transport: String?,
        createdAt: String,
        deliveredAt: String?,
        completedAt: String?,
        expiresAt: String?,
        attemptCount: Int?,
        errorSummary: String?,
        resultSummary: String?,
        actionAuditId: String?,
        embeddedCommandId: String?
    ) {
        self.id = id
        self.kind = kind
        self.deviceId = deviceId
        self.deviceLabel = deviceLabel
        self.action = action
        self.status = status
        self.runtimeKind = runtimeKind
        self.transport = transport
        self.createdAt = createdAt
        self.deliveredAt = deliveredAt
        self.completedAt = completedAt
        self.expiresAt = expiresAt
        self.attemptCount = attemptCount
        self.errorSummary = errorSummary
        self.resultSummary = resultSummary
        self.actionAuditId = actionAuditId
        self.embeddedCommandId = embeddedCommandId
    }
}

public enum ConnectedDeviceEventRuleCondition: Codable, Equatable, Sendable {
    case payloadEquals(path: String, value: JSONValue)
    case numberGreaterThan(path: String, value: Double)
    case numberLessThan(path: String, value: Double)
    case timeWindow(timezone: String?, start: String, end: String)
    case unknown(JSONValue)

    public enum OperatorValue: String, Codable, Sendable {
        case payloadEquals = "payload_equals"
        case numberGreaterThan = "number_greater_than"
        case numberLessThan = "number_less_than"
        case timeWindow = "time_window"
    }

    private enum CodingKeys: String, CodingKey {
        case operatorValue = "operator"
        case path
        case value
        case timezone
        case start
        case end
    }

    public init(from decoder: Decoder) throws {
        let raw = try JSONValue(from: decoder)
        if let object = raw.objectValue {
            let allowed = Set(["operator", "path", "value", "timezone", "start", "end"])
            if !Set(object.keys).isSubset(of: allowed) {
                self = .unknown(raw)
                return
            }
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let operatorValue = try? container.decode(OperatorValue.self, forKey: .operatorValue) else {
            self = .unknown(try JSONValue(from: decoder))
            return
        }

        switch operatorValue {
        case .payloadEquals:
            self = .payloadEquals(
                path: try container.decode(String.self, forKey: .path),
                value: try container.decode(JSONValue.self, forKey: .value)
            )
        case .numberGreaterThan:
            self = .numberGreaterThan(
                path: try container.decode(String.self, forKey: .path),
                value: try container.decode(Double.self, forKey: .value)
            )
        case .numberLessThan:
            self = .numberLessThan(
                path: try container.decode(String.self, forKey: .path),
                value: try container.decode(Double.self, forKey: .value)
            )
        case .timeWindow:
            self = .timeWindow(
                timezone: try container.decodeIfPresent(String.self, forKey: .timezone),
                start: try container.decode(String.self, forKey: .start),
                end: try container.decode(String.self, forKey: .end)
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        if case .unknown(let value) = self {
            try value.encode(to: encoder)
            return
        }
        var container = encoder.container(keyedBy: CodingKeys.self)

        switch self {
        case .payloadEquals(let path, let value):
            try container.encode(OperatorValue.payloadEquals, forKey: .operatorValue)
            try container.encode(path, forKey: .path)
            try container.encode(value, forKey: .value)
        case .numberGreaterThan(let path, let value):
            try container.encode(OperatorValue.numberGreaterThan, forKey: .operatorValue)
            try container.encode(path, forKey: .path)
            try container.encode(value, forKey: .value)
        case .numberLessThan(let path, let value):
            try container.encode(OperatorValue.numberLessThan, forKey: .operatorValue)
            try container.encode(path, forKey: .path)
            try container.encode(value, forKey: .value)
        case .timeWindow(let timezone, let start, let end):
            try container.encode(OperatorValue.timeWindow, forKey: .operatorValue)
            try container.encodeIfPresent(timezone, forKey: .timezone)
            try container.encode(start, forKey: .start)
            try container.encode(end, forKey: .end)
        case .unknown: break
        }
    }
}

public struct ConnectedDeviceEventRule: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let enabled: Bool
    public let deviceId: String?
    public let eventType: String
    public let condition: ConnectedDeviceEventRuleCondition?
    public let cooldownSeconds: Int
    public let failureBackoffSeconds: Int
    public let hourlyAttemptLimit: Int
    public let effects: [DeviceRuleEffect]
    public let originConversationId: String?
    public let targetConversationId: String?
    public let lastAttemptedAt: String?
    public let lastTriggeredAt: String?
    public let lastErrorAt: String?
    public let lastMatchedEventId: String?
    public let attemptCount: Int
    public let triggerCount: Int
    public let lastError: String?
    public let createdAt: String
    public let updatedAt: String

    public init(
        id: String,
        name: String,
        enabled: Bool,
        deviceId: String?,
        eventType: String,
        condition: ConnectedDeviceEventRuleCondition?,
        cooldownSeconds: Int,
        failureBackoffSeconds: Int,
        hourlyAttemptLimit: Int,
        effects: [DeviceRuleEffect],
        originConversationId: String?,
        targetConversationId: String?,
        lastAttemptedAt: String?,
        lastTriggeredAt: String?,
        lastErrorAt: String?,
        lastMatchedEventId: String?,
        attemptCount: Int,
        triggerCount: Int,
        lastError: String?,
        createdAt: String,
        updatedAt: String
    ) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.deviceId = deviceId
        self.eventType = eventType
        self.condition = condition
        self.cooldownSeconds = cooldownSeconds
        self.failureBackoffSeconds = failureBackoffSeconds
        self.hourlyAttemptLimit = hourlyAttemptLimit
        self.effects = effects
        self.originConversationId = originConversationId
        self.targetConversationId = targetConversationId
        self.lastAttemptedAt = lastAttemptedAt
        self.lastTriggeredAt = lastTriggeredAt
        self.lastErrorAt = lastErrorAt
        self.lastMatchedEventId = lastMatchedEventId
        self.attemptCount = attemptCount
        self.triggerCount = triggerCount
        self.lastError = lastError
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct CreateConnectedDeviceEventRuleRequest: Codable, Equatable, Sendable {
    public let name: String?
    public let enabled: Bool?
    public let deviceId: String?
    public let eventType: String
    public let condition: ConnectedDeviceEventRuleCondition?
    public let cooldownSeconds: Int?
    public let failureBackoffSeconds: Int?
    public let hourlyAttemptLimit: Int?
    public let effects: [DeviceRuleEffect]?
    public let originConversationId: String?

    public init(
        name: String?,
        enabled: Bool?,
        deviceId: String?,
        eventType: String,
        condition: ConnectedDeviceEventRuleCondition?,
        cooldownSeconds: Int?,
        failureBackoffSeconds: Int?,
        hourlyAttemptLimit: Int?,
        effects: [DeviceRuleEffect]?,
        originConversationId: String?
    ) {
        self.name = name
        self.enabled = enabled
        self.deviceId = deviceId
        self.eventType = eventType
        self.condition = condition
        self.cooldownSeconds = cooldownSeconds
        self.failureBackoffSeconds = failureBackoffSeconds
        self.hourlyAttemptLimit = hourlyAttemptLimit
        self.effects = effects
        self.originConversationId = originConversationId
    }
}

public struct UpdateConnectedDeviceEventRuleRequest: Encodable, Equatable, Sendable {
    public let name: String?
    public let enabled: Bool?
    public let deviceId: String?
    public let eventType: String?
    public let condition: ConnectedDeviceEventRuleCondition?
    public let cooldownSeconds: Int?
    public let failureBackoffSeconds: Int?
    public let hourlyAttemptLimit: Int?
    public let effects: [DeviceRuleEffect]?
    public let originConversationId: String?

    private enum CodingKeys: String, CodingKey {
        case name
        case enabled
        case deviceId
        case eventType
        case condition
        case cooldownSeconds
        case failureBackoffSeconds
        case hourlyAttemptLimit
        case effects
        case originConversationId
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(enabled, forKey: .enabled)
        try container.encode(deviceId, forKey: .deviceId)
        try container.encodeIfPresent(eventType, forKey: .eventType)
        try container.encode(condition, forKey: .condition)
        try container.encodeIfPresent(cooldownSeconds, forKey: .cooldownSeconds)
        try container.encodeIfPresent(failureBackoffSeconds, forKey: .failureBackoffSeconds)
        try container.encodeIfPresent(hourlyAttemptLimit, forKey: .hourlyAttemptLimit)
        try container.encodeIfPresent(effects, forKey: .effects)
        try container.encodeIfPresent(originConversationId, forKey: .originConversationId)
    }

    public init(
        name: String?,
        enabled: Bool?,
        deviceId: String?,
        eventType: String?,
        condition: ConnectedDeviceEventRuleCondition?,
        cooldownSeconds: Int?,
        failureBackoffSeconds: Int?,
        hourlyAttemptLimit: Int?,
        effects: [DeviceRuleEffect]?,
        originConversationId: String?
    ) {
        self.name = name
        self.enabled = enabled
        self.deviceId = deviceId
        self.eventType = eventType
        self.condition = condition
        self.cooldownSeconds = cooldownSeconds
        self.failureBackoffSeconds = failureBackoffSeconds
        self.hourlyAttemptLimit = hourlyAttemptLimit
        self.effects = effects
        self.originConversationId = originConversationId
    }
}

public struct ConnectedDeviceEnrollment: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let status: String
    public let requestedLabel: String?
    public let requestedDeviceKind: String?
    public let requestedDeviceName: String?
    public let runtimeKind: String
    public let expiresAt: String
    public let consumedAt: String?
    public let revokedAt: String?
    public let deviceId: String?
    public let credentialId: String?
    public let createdAt: String
    public let updatedAt: String
    public var requestedTransport: String?

    public init(
        id: String,
        status: String,
        requestedLabel: String?,
        requestedDeviceKind: String?,
        requestedDeviceName: String?,
        runtimeKind: String,
        expiresAt: String,
        consumedAt: String?,
        revokedAt: String?,
        deviceId: String?,
        credentialId: String?,
        createdAt: String,
        updatedAt: String,
        requestedTransport: String? = nil
    ) {
        self.id = id
        self.status = status
        self.requestedLabel = requestedLabel
        self.requestedDeviceKind = requestedDeviceKind
        self.requestedDeviceName = requestedDeviceName
        self.runtimeKind = runtimeKind
        self.expiresAt = expiresAt
        self.consumedAt = consumedAt
        self.revokedAt = revokedAt
        self.deviceId = deviceId
        self.credentialId = credentialId
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.requestedTransport = requestedTransport
    }
}

public struct ConnectedDeviceCredentialMetadata: Codable, Equatable, Sendable {
    public let id: String
    public let deviceId: String
    public let method: String
    public let keyPrefix: String
    public let scopes: [String]
    public let expiresAt: String?
    public let rotatedAt: String?
    public let createdAt: String

    public init(
        id: String,
        deviceId: String,
        method: String,
        keyPrefix: String,
        scopes: [String],
        expiresAt: String?,
        rotatedAt: String?,
        createdAt: String
    ) {
        self.id = id
        self.deviceId = deviceId
        self.method = method
        self.keyPrefix = keyPrefix
        self.scopes = scopes
        self.expiresAt = expiresAt
        self.rotatedAt = rotatedAt
        self.createdAt = createdAt
    }
}

public struct RotateConnectedDeviceCredentialResponse: Codable, Equatable, Sendable {
    public let credential: ConnectedDeviceCredentialMetadata
    public let deviceId: String
    public let keyPrefix: String
    public let deviceKey: String

    public init(
        credential: ConnectedDeviceCredentialMetadata,
        deviceId: String,
        keyPrefix: String,
        deviceKey: String
    ) {
        self.credential = credential
        self.deviceId = deviceId
        self.keyPrefix = keyPrefix
        self.deviceKey = deviceKey
    }
}

public struct ConnectedDevicesResponse: Codable, Equatable, Sendable {
    public let devices: [ConnectedDevice]

    public init(devices: [ConnectedDevice]) {
        self.devices = devices
    }
}

public struct ConnectedDeviceEnrollmentsResponse: Codable, Equatable, Sendable {
    public let enrollments: [ConnectedDeviceEnrollment]

    public init(enrollments: [ConnectedDeviceEnrollment]) {
        self.enrollments = enrollments
    }
}

public struct ConnectedDeviceEnrollmentResponse: Codable, Equatable, Sendable {
    public let enrollment: ConnectedDeviceEnrollment

    public init(enrollment: ConnectedDeviceEnrollment) {
        self.enrollment = enrollment
    }
}

public struct ConnectedDeviceConnectionsResponse: Codable, Equatable, Sendable {
    public let connections: [ConnectedDeviceConnection]

    public init(connections: [ConnectedDeviceConnection]) {
        self.connections = connections
    }
}

public struct ConnectedDeviceAuditResponse: Codable, Equatable, Sendable {
    public let audit: [ConnectedDeviceActionAudit]

    public init(audit: [ConnectedDeviceActionAudit]) {
        self.audit = audit
    }
}

public struct ConnectedDeviceEventsResponse: Codable, Equatable, Sendable {
    public let events: [ConnectedDeviceEvent]

    public init(events: [ConnectedDeviceEvent]) {
        self.events = events
    }
}

public struct ConnectedDeviceCommandsResponse: Codable, Equatable, Sendable {
    public let commands: [ConnectedDeviceCommandHistoryItem]

    public init(commands: [ConnectedDeviceCommandHistoryItem]) {
        self.commands = commands
    }
}

public struct ConnectedDeviceEventRulesResponse: Codable, Equatable, Sendable {
    public let rules: [ConnectedDeviceEventRule]

    public init(rules: [ConnectedDeviceEventRule]) {
        self.rules = rules
    }
}

public struct ConnectedDeviceEventRuleResponse: Codable, Equatable, Sendable {
    public let rule: ConnectedDeviceEventRule

    public init(rule: ConnectedDeviceEventRule) {
        self.rule = rule
    }
}
