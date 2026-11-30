import GaiaSDK
import SwiftUI

struct DeviceRuleEffectsEditor: View {
    @Binding var effects: [DeviceRuleEffect]
    let devices: [ConnectedDevice]
    let eventDeviceId: String
    let eventType: String

    var body: some View {
        ForEach($effects) { $effect in
            Section {
                DeviceRuleEffectFields(effect: $effect, devices: devices, eventDeviceId: eventDeviceId, eventType: eventType)
                HStack {
                    Button { move(effect.id, offset: -1) } label: { Image(systemName: "arrow.up").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
                        .disabled(effects.first?.id == effect.id).accessibilityLabel("Move effect earlier")
                    Button { move(effect.id, offset: 1) } label: { Image(systemName: "arrow.down").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
                        .disabled(effects.last?.id == effect.id).accessibilityLabel("Move effect later")
                    Spacer()
                    Button(role: .destructive) { effects.removeAll { $0.id == effect.id } } label: { Image(systemName: "trash").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
                        .accessibilityLabel("Remove effect")
                }.buttonStyle(.borderless)
            } header: { Text(effect.type == "realtime_media" ? "Camera Action" : effect.type.replacingOccurrences(of: "_", with: " ").capitalized) }
        }
        Section {
            Menu {
                ForEach(DeviceRuleEffect.types, id: \.self) { type in
                    Button(type.replacingOccurrences(of: "_", with: " ").capitalized) { effects.append(DeviceRuleEffect(type: type)) }
                }
            } label: { Label("Add effect", systemImage: "plus") }.disabled(effects.count >= 10)
        }
    }

    private func move(_ id: String, offset: Int) {
        guard let index = effects.firstIndex(where: { $0.id == id }), effects.indices.contains(index + offset) else { return }
        effects.swapAt(index, index + offset)
    }
}

private struct DeviceRuleEffectFields: View {
    @Binding var effect: DeviceRuleEffect
    let devices: [ConnectedDevice]
    let eventDeviceId: String
    let eventType: String

    private var candidates: [ConnectedDevice] {
        effect.targetCandidates(devices: devices, eventDeviceId: eventDeviceId, eventType: eventType)
    }
    private var actions: [String] {
        guard let first = candidates.first else { return [] }
        return (first.supportedActions ?? []).filter { action in candidates.allSatisfy { ($0.supportedActions ?? []).contains(action) } }.sorted()
    }
    private var sources: [RealtimeMediaSource] {
        guard let first = candidates.first else { return [] }
        return first.mediaSources.filter { source in source.publisherModes.contains("whip") && candidates.allSatisfy { device in
            device.mediaSources.contains { $0.sourceId == source.sourceId && $0.publisherModes.contains("whip") }
        } }
    }
    private var profiles: [RealtimeMediaProfile] {
        (sources.first { $0.sourceId == effect.string("sourceId") }?.profiles ?? []).filter { profile in
            candidates.allSatisfy { device in device.mediaSources.contains { source in
                source.sourceId == effect.string("sourceId") && source.profiles.contains { $0.id == profile.id }
            } }
        }
    }

    @ViewBuilder var body: some View {
        if !effect.supported {
            Label("Unsupported effect, preserved unchanged", systemImage: "lock")
        } else {
            TextField("Label", text: text("label"))
            Toggle("Enabled", isOn: flag("enabled", default: true))
            Toggle("Required", isOn: flag("required", default: true))
            LabeledContent("Delay (seconds)") {
                TextField("0", value: number("delaySeconds"), format: .number).keyboardType(.numberPad).multilineTextAlignment(.trailing)
            }
            if ["invoke_device_action", "realtime_media"].contains(effect.type) {
                Picker("Target", selection: $effect.targetDeviceId) {
                    Text("Event Device").tag("")
                    ForEach(devices) { Text($0.fleetName).tag($0.id) }
                }
            }
            if effect.type == "realtime_media" { cameraFields }
            else if effect.type == "invoke_device_action" { actionFields }
            else { messageFields }
        }
    }

    private var messageFields: some View {
        Group {
            Picker("Delivery", selection: text("delivery", default: effect.type == "notify" ? "notification_only" : "dedicated_conversation")) {
                if effect.type == "notify" { Text("Notification Only").tag("notification_only") }
                Text("Dedicated Conversation").tag("dedicated_conversation")
                if effect.string("delivery") == "origin_conversation" { Text("Origin Conversation").tag("origin_conversation") }
            }
            TextField("Title", text: text("title"))
            TextField("Message", text: text("message"), axis: .vertical).lineLimit(2...5)
            if effect.type == "run_ai" {
                TextField("Instructions", text: text("instructions"), axis: .vertical).lineLimit(3...7)
                Toggle("Notify on completion", isOn: flag("notifyOnCompletion", default: true))
            } else if effect.type == "post_message" { Toggle("Notify", isOn: flag("notify", default: true)) }
            if effect.type != "notify" { Toggle("Include event media", isOn: flag("includeEventMedia")) }
        }
    }

    private var cameraFields: some View {
        Group {
            Picker("Operation", selection: text("operation", default: "start_stream")) {
                Text("Start Stream").tag("start_stream")
                Text("Start Recording").tag("start_recording")
                Text("Analyze").tag("analyze_stream")
            }
            Picker("Source", selection: text("sourceId")) {
                Text("Choose source").tag("")
                ForEach(sources) { Text($0.label ?? $0.sourceId).tag($0.sourceId) }
                if !effect.string("sourceId").isEmpty, !sources.contains(where: { $0.sourceId == effect.string("sourceId") }) {
                    Text("Unavailable: \(effect.string("sourceId"))").tag(effect.string("sourceId"))
                }
            }
            Picker("Profile", selection: text("profileId")) {
                Text("Choose profile").tag("")
                ForEach(profiles) { Text($0.title).tag($0.id) }
                if !effect.string("profileId").isEmpty, !profiles.contains(where: { $0.id == effect.string("profileId") }) {
                    Text("Unavailable: \(effect.string("profileId"))").tag(effect.string("profileId"))
                }
            }
            LabeledContent("Duration (seconds)") {
                TextField("300", value: number("maximumSeconds", default: 300), format: .number).keyboardType(.numberPad).multilineTextAlignment(.trailing)
            }
            Text("30 seconds to 30 minutes").font(.caption).foregroundStyle(.secondary)
            if effect.string("operation") == "analyze_stream" {
                TextField("Analysis prompt", text: text("prompt"), axis: .vertical).lineLimit(3...7)
                Stepper("Frames: \(Int(effect.number("frameCount", default: 1)))", value: number("frameCount", default: 1), in: 1...5)
                Toggle("Retain evidence in Media Library", isOn: flag("retainEvidence"))
            }
        }
    }

    private var actionFields: some View {
        Group {
            Picker("Action", selection: text("action")) {
                Text("Choose action").tag("")
                ForEach(actions, id: \.self) { Text($0).tag($0) }
                if !effect.string("action").isEmpty, !actions.contains(effect.string("action")) {
                    Text("Unavailable: \(effect.string("action"))").tag(effect.string("action"))
                }
            }
            .onChange(of: effect.string("action")) { _, action in
                let parameters = candidates.first?.actionDescriptors?.first { $0.action == action }?.parameters ?? []
                effect.payload = Dictionary(uniqueKeysWithValues: parameters.compactMap { parameter in
                    (parameter.defaultValue ?? (parameter.type == "boolean" ? .bool(false) : nil)).map { (parameter.name, $0) }
                })
            }
            let parameters = candidates.first?.actionDescriptors?.first { $0.action == effect.string("action") }?.parameters ?? []
            ForEach(parameters) { parameter in
                DeviceActionParameterField(parameter: parameter, payload: Binding(get: { effect.payload }, set: { effect.payload = $0 }))
            }
            Picker("Permission", selection: text("requiredPermission")) {
                Text("Default").tag("")
                ForEach(["read", "write", "shell", "gui"], id: \.self) { Text($0).tag($0) }
            }
            LabeledContent("Timeout (milliseconds)") {
                TextField("30000", value: number("timeoutMs", default: 30000), format: .number).keyboardType(.numberPad).multilineTextAlignment(.trailing)
            }
        }
    }

    private func text(_ key: String, default fallback: String = "") -> Binding<String> {
        Binding(get: { effect.string(key, default: fallback) }, set: { value in
            effect.fields[key] = value.isEmpty ? nil : .string(value)
        })
    }
    private func flag(_ key: String, default fallback: Bool = false) -> Binding<Bool> {
        Binding(get: { effect.flag(key, default: fallback) }, set: { effect.fields[key] = .bool($0) })
    }
    private func number(_ key: String, default fallback: Double = 0) -> Binding<Double> {
        Binding(get: { effect.number(key, default: fallback) }, set: { effect.fields[key] = .number($0) })
    }
}

private struct DeviceActionParameterField: View {
    let parameter: DeviceActionParameterDescriptor
    @Binding var payload: [String: JSONValue]
    private var value: JSONValue? { payload[parameter.name] ?? parameter.defaultValue }

    var body: some View {
        Group {
            switch parameter.type {
            case "boolean":
                Toggle(parameter.label, isOn: Binding(get: { value?.boolValue ?? false }, set: { payload[parameter.name] = .bool($0) }))
            case "number", "integer":
                TextField(parameter.label, text: Binding(get: {
                    if case .number(let number)? = value { return String(number) }; return ""
                }, set: { text in payload[parameter.name] = Double(text).map(JSONValue.number) ?? (text.isEmpty ? nil : .string(text)) }))
                .keyboardType(.numbersAndPunctuation)
            case "enum":
                Picker(parameter.label, selection: Binding(get: {
                    parameter.options?.firstIndex { $0.value == value } ?? -1
                }, set: { index in
                    guard let options = parameter.options, options.indices.contains(index) else { payload[parameter.name] = nil; return }
                    payload[parameter.name] = options[index].value
                })) {
                    Text("Choose value").tag(-1)
                    ForEach(Array((parameter.options ?? []).enumerated()), id: \.offset) { index, option in Text(option.label).tag(index) }
                }
            case "string":
                TextField(parameter.label, text: Binding(get: { value?.stringValue ?? "" }, set: { payload[parameter.name] = .string($0) }))
            default: Label("\(parameter.label): unsupported type", systemImage: "lock")
            }
        }
    }
}
