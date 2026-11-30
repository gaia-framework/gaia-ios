import Foundation

public struct ConnectedDeviceRuntimeMetadata: Codable, Equatable, Sendable {
    public let name: String
    public let instance: String
    public let profile: String?
    public let executionIdentity: String
    public let effectiveUserClass: String
    public let displayBackend: String

    public init(
        name: String,
        instance: String,
        profile: String?,
        executionIdentity: String,
        effectiveUserClass: String,
        displayBackend: String
    ) {
        self.name = name
        self.instance = instance
        self.profile = profile
        self.executionIdentity = executionIdentity
        self.effectiveUserClass = effectiveUserClass
        self.displayBackend = displayBackend
    }
}

public struct ConnectedDeviceDeliveryHealth: Codable, Equatable, Sendable {
    public let pendingCount: Int
    public let pendingBytes: Int
    public let oldestPendingAgeMs: Double?
    public let overflowed: Bool

    public init(pendingCount: Int, pendingBytes: Int, oldestPendingAgeMs: Double?, overflowed: Bool) {
        self.pendingCount = pendingCount
        self.pendingBytes = pendingBytes
        self.oldestPendingAgeMs = oldestPendingAgeMs
        self.overflowed = overflowed
    }
}

public struct ConnectedDeviceRuntime: Codable, Equatable, Identifiable, Sendable {
    public let name: String
    public let displayName: String
    public let runtimeKind: String?
    public let identityMode: String?
    public let transport: String?
    public let supportedTransports: [String]?
    public let mqttProvider: String?
    public let description: String?
    public let defaultDeviceKind: String?
    public let defaultLabel: String?
    public let exampleDeviceName: String?
    public var id: String { name }

    public init(
        name: String,
        displayName: String,
        runtimeKind: String?,
        identityMode: String?,
        transport: String?,
        supportedTransports: [String]?,
        mqttProvider: String?,
        description: String?,
        defaultDeviceKind: String?,
        defaultLabel: String?,
        exampleDeviceName: String?
    ) {
        self.name = name
        self.displayName = displayName
        self.runtimeKind = runtimeKind
        self.identityMode = identityMode
        self.transport = transport
        self.supportedTransports = supportedTransports
        self.mqttProvider = mqttProvider
        self.description = description
        self.defaultDeviceKind = defaultDeviceKind
        self.defaultLabel = defaultLabel
        self.exampleDeviceName = exampleDeviceName
    }
}

public struct ConnectedDeviceRuntimeResponse: Decodable, Sendable {
    public let runtimes: [ConnectedDeviceRuntime]
    public init(runtimes: [ConnectedDeviceRuntime]) {
        self.runtimes = runtimes
    }
}

public struct CreateDeviceEnrollmentRequest: Encodable, Sendable {
    public let label: String?
    public let deviceKind: String?
    public let deviceName: String?
    public let runtimeKind: String
    public let transport: String
    public let expiresInMinutes: Int

    public init(
        label: String?,
        deviceKind: String?,
        deviceName: String?,
        runtimeKind: String,
        transport: String,
        expiresInMinutes: Int
    ) {
        self.label = label
        self.deviceKind = deviceKind
        self.deviceName = deviceName
        self.runtimeKind = runtimeKind
        self.transport = transport
        self.expiresInMinutes = expiresInMinutes
    }
}

public struct CreateDeviceEnrollmentResponse: Decodable, Sendable {
    public let enrollment: ConnectedDeviceEnrollment
    public let userCode: String

    public init(enrollment: ConnectedDeviceEnrollment, userCode: String) {
        self.enrollment = enrollment
        self.userCode = userCode
    }
}

public struct DeviceEnrollmentForm: Sendable {
    public init() {}

    public var label = ""
    public var deviceKind = "raspberry_pi"
    public var deviceName = ""
    public var runtimeName = ""
    public var transport = "local_agent_websocket"
    public var expiresInMinutes = 10

    public func request(catalog: [ConnectedDeviceRuntime]) throws -> CreateDeviceEnrollmentRequest {
        guard label.count <= 120, deviceName.count <= 120, deviceKind.count <= 80,
            (1...60).contains(expiresInMinutes),
            ["local_agent_websocket", "mqtt", "usb_serial_bridge", "embedded_http"].contains(transport)
        else {
            throw DeviceFormError("Check device field lengths, transport, and the 1 to 60 minute expiry.")
        }
        guard !runtimeName.isEmpty, runtimeName.count <= 80,
            runtimeName.range(of: "^[A-Za-z0-9._:-]+$", options: .regularExpression) != nil
        else {
            throw DeviceFormError("Enter a runtime name using letters, numbers, dots, underscores, colons, or hyphens.")
        }
        let runtime = catalog.first { $0.name == runtimeName }
        let transports = runtime?.supportedTransports ?? [runtime?.transport ?? "local_agent_websocket"]
        guard runtime == nil || transports.contains(transport) else {
            throw DeviceFormError("This runtime does not support the selected transport.")
        }
        func optional(_ text: String) -> String? {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return CreateDeviceEnrollmentRequest(
            label: optional(label), deviceKind: optional(deviceKind), deviceName: optional(deviceName),
            runtimeKind: runtime?.runtimeKind ?? (transport == "embedded_http" ? "embedded_http" : "local_agent"),
            transport: transport, expiresInMinutes: expiresInMinutes)
    }

    public func command(code: String, backend: String) -> String {
        // Shell-quote only generated/copyable arguments; never interpolate a credential into a launch URL.
        func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        return
            "yarn gaia-device enroll --runtime \(quote(runtimeName)) --transport \(quote(transport)) --backend \(quote(backend)) --code \(quote(code))"
    }
}
