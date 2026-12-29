import Foundation

// Retain the original wire object, including fields newer than this client.
public struct DeviceRuleEffect: Codable, Equatable, Identifiable, Sendable {
    public var fields: [String: JSONValue]
    private var localID = UUID().uuidString
    public var id: String { string("id").isEmpty ? localID : string("id") }
    public static let types = ["notify", "post_message", "run_ai", "invoke_device_action", "realtime_media"]
    public var type: String { string("type") }
    public var supported: Bool { Self.types.contains(type) }

    public init(type: String = "notify") {
        fields = ["type": .string(type), "enabled": .bool(true), "required": .bool(true)]
        if type == "realtime_media" {
            fields.merge([
                "operation": .string("start_stream"), "maximumSeconds": .number(300),
                "frameCount": .number(1), "retainEvidence": .bool(false),
            ]) { _, new in new }
        }
    }

    public init(from decoder: Decoder) throws {
        fields = try decoder.singleValueContainer().decode([String: JSONValue].self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(fields)
    }

    public func string(_ key: String, default fallback: String = "") -> String {
        if case .string(let value)? = fields[key] { return value }
        return fallback
    }
    public func number(_ key: String, default fallback: Double = 0) -> Double {
        if case .number(let value)? = fields[key] { return value }
        return fallback
    }
    public func flag(_ key: String, default fallback: Bool = false) -> Bool {
        if case .bool(let value)? = fields[key] { return value }
        return fallback
    }
    public var targetDeviceId: String {
        get {
            if case .object(let target)? = fields["target"], case .string(let value)? = target["deviceId"] {
                return value
            }
            return ""
        }
        set {
            fields["target"] = .object(
                newValue.isEmpty
                    ? ["kind": .string("event_device")] : ["kind": .string("device"), "deviceId": .string(newValue)])
        }
    }
    public var payload: [String: JSONValue] {
        get {
            if case .object(let value)? = fields["payload"] { return value }
            return [:]
        }
        set { fields["payload"] = .object(newValue) }
    }

    public func targetCandidates(devices: [ConnectedDevice], eventDeviceId: String, eventType: String = "")
        -> [ConnectedDevice]
    {
        let target = targetDeviceId.isEmpty ? eventDeviceId : targetDeviceId
        if !target.isEmpty { return devices.filter { $0.id == target } }
        guard !eventType.isEmpty else { return devices }
        return devices.filter { device in
            let events = device.latestConnection?.supportedEvents ?? device.supportedEvents ?? []
            let descriptors = device.latestConnection?.eventDescriptors ?? device.eventDescriptors ?? []
            return events.contains(eventType) || descriptors.contains { $0.event == eventType }
        }
    }

    public func validate(devices: [ConnectedDevice], eventDeviceId: String, eventType: String = "") throws {
        guard supported else {
            throw DeviceFormError("This effect is newer than this app. Preserve it unchanged or remove it explicitly.")
        }
        guard (0...300).contains(number("delaySeconds")), number("delaySeconds").rounded() == number("delaySeconds")
        else { throw DeviceFormError("Effect delay must be 0 to 300 whole seconds.") }
        if type == "run_ai", string("instructions").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw DeviceFormError("Run GAIA needs instructions.")
        }
        guard type == "realtime_media" || type == "invoke_device_action" else { return }
        let candidates = targetCandidates(devices: devices, eventDeviceId: eventDeviceId, eventType: eventType)
        guard !candidates.isEmpty else {
            throw DeviceFormError("Choose a target device or an event advertised by a current device.")
        }
        if type == "invoke_device_action" {
            let action = string("action")
            guard !action.isEmpty, candidates.allSatisfy({ ($0.supportedActions ?? []).contains(action) }) else {
                throw DeviceFormError("Choose an action advertised by every possible target device.")
            }
            for device in candidates {
                let parameters = device.actionDescriptors?.first { $0.action == action }?.parameters ?? []
                for parameter in parameters {
                    try parameter.validate(payload[parameter.name] ?? parameter.defaultValue)
                }
            }
            if fields["timeoutMs"] != nil,
                !(500...120000).contains(number("timeoutMs")) || number("timeoutMs").rounded() != number("timeoutMs")
            {
                throw DeviceFormError("Action timeout must be 500 to 120,000 whole milliseconds.")
            }
            return
        }
        guard ["start_stream", "start_recording", "analyze_stream"].contains(string("operation")),
            (30...1800).contains(number("maximumSeconds", default: 300)),
            number("maximumSeconds", default: 300).rounded() == number("maximumSeconds", default: 300),
            (1...5).contains(number("frameCount", default: 1)),
            number("frameCount", default: 1).rounded() == number("frameCount", default: 1),
            string("prompt").count <= 8000
        else { throw DeviceFormError("Check camera duration, frame count, and prompt limits.") }
        if string("operation") == "analyze_stream",
            string("prompt").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            throw DeviceFormError("Camera analysis needs a prompt.")
        }
        func supportedSource(_ source: RealtimeMediaSource) -> Bool {
            source.sourceId == string("sourceId") && source.publisherModes.contains("whip")
                && source.profiles.contains { $0.id == string("profileId") }
        }
        guard candidates.allSatisfy({ $0.mediaSources.contains(where: supportedSource) })
        else { throw DeviceFormError("Choose a WHIP source and profile advertised by every possible target device.") }
    }
}

public struct DeviceActionParameterOption: Codable, Equatable, Sendable {
    public let label: String
    public let value: JSONValue

    public init(label: String, value: JSONValue) {
        self.label = label
        self.value = value
    }
}

public struct DeviceActionParameterDescriptor: Codable, Equatable, Identifiable, Sendable {
    public let name: String
    public let label: String
    public let type: String
    public let required: Bool?
    public let description: String?
    public let defaultValue: JSONValue?
    public let min: Double?
    public let max: Double?
    public let step: Double?
    public let unit: String?
    public let options: [DeviceActionParameterOption]?
    public let advanced: Bool?
    public var id: String { name }

    public func validate(_ value: JSONValue?) throws {
        guard let value else {
            if required == true { throw DeviceFormError("\(label) is required.") }
            return
        }
        switch (type, value) {
        case ("string", .string), ("boolean", .bool): return
        case ("number", .number(let number)), ("integer", .number(let number)):
            guard number.isFinite, min.map({ number >= $0 }) ?? true,
                max.map({ number <= $0 }) ?? true, type != "integer" || number.rounded() == number
            else {
                throw DeviceFormError("\(label) is outside its allowed range.")
            }
        case ("enum", _):
            guard options?.contains(where: { $0.value == value }) == true else {
                throw DeviceFormError("Choose a valid \(label).")
            }
        default: throw DeviceFormError("\(label) has an unsupported or invalid value type.")
        }
    }

    public init(
        name: String,
        label: String,
        type: String,
        required: Bool?,
        description: String?,
        defaultValue: JSONValue?,
        min: Double?,
        max: Double?,
        step: Double?,
        unit: String?,
        options: [DeviceActionParameterOption]?,
        advanced: Bool?
    ) {
        self.name = name
        self.label = label
        self.type = type
        self.required = required
        self.description = description
        self.defaultValue = defaultValue
        self.min = min
        self.max = max
        self.step = step
        self.unit = unit
        self.options = options
        self.advanced = advanced
    }
}

public struct DeviceFormError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
