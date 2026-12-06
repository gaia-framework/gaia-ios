import GaiaSDK
import SwiftUI

struct WatcherSourceFields: View {
    let tools: ToolService
    let devices: ConnectedDeviceService
    let event: Bool
    @Binding var source: String
    @Binding var deviceID: String
    @Binding var stream: String
    @Binding var arguments: String
    @Binding var requiredKeys: [String]

    @State private var functions: [ToolFunction] = []
    @State private var fleet: [ConnectedDevice] = []
    @State private var loadError: String?
    @State private var loading = false

    private var device: ConnectedDevice? { fleet.first { $0.id == deviceID } }
    private var function: ToolFunction? { functions.first { $0.name == source } }
    private var eventOptions: [SourceOption] {
        let descriptors = device?.latestConnection?.eventDescriptors ?? device?.eventDescriptors ?? []
        let names = device?.latestConnection?.supportedEvents ?? device?.supportedEvents ?? []
        return Set(names + descriptors.map(\.event)).sorted().map { name in
            SourceOption(id: name, label: descriptors.first { $0.event == name }?.label ?? name)
        }
    }

    var body: some View {
        Section {
            if loading { ProgressView("Loading sources") }
            if let loadError { Text(loadError).foregroundStyle(.red) }
            if event {
                picker("Device", id: deviceID, options: fleet.map { SourceOption(id: $0.id, label: $0.label ?? $0.deviceName ?? $0.id) }) { value in
                    guard value != deviceID else { return }
                    deviceID = value
                    source = ""
                    stream = ""
                }
                picker("Advertised event", id: source, options: eventOptions) { value in
                    if source != value { source = value; stream = "" }
                }
                TextField("Stream key (optional)", text: $stream).textInputAutocapitalization(.never).autocorrectionDisabled()
                Text("Leave blank for all streams of this event. For example, bench follows the Pi workbench sensor.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                picker("Function", id: source, options: functions.map { SourceOption(id: $0.name, label: $0.name, detail: $0.description) }) { value in
                    if source != value { source = value; arguments = "{}" }
                }
                if let description = function?.description { Text(description).font(.footnote).foregroundStyle(.secondary) }
                WatcherArgumentFields(schema: function?.parameters ?? [:], text: $arguments).id(source)
            }
        }
        .onChange(of: function?.parameters?["required"]?.arrayValue?.compactMap(\.stringValue) ?? [], initial: true) { _, keys in
            requiredKeys = keys
        }
        .task(id: event) {
            loading = true
            loadError = nil
            do {
                if event {
                    let result = try await devices.listDevices()
                    try Task.checkCancellation()
                    fleet = result.filter { $0.status != "revoked" }
                } else {
                    let result = try await tools.listTools()
                    try Task.checkCancellation()
                    functions = result.filter { $0.provider == "gaia-framework" }.flatMap(\.functions).sorted { $0.name < $1.name }
                }
            } catch {
                guard !Task.isCancelled else { return }
                loadError = error.localizedDescription
            }
            loading = false
        }
    }

    private func picker(_ title: String, id: String, options: [SourceOption], choose: @escaping (String) -> Void) -> some View {
        NavigationLink {
            SourceList(title: title, options: options, selected: id, choose: choose)
        } label: {
            LabeledContent(title, value: options.first { $0.id == id }?.label ?? (id.isEmpty ? "Choose" : id))
        }
    }
}

private struct SourceOption: Identifiable {
    let id: String
    let label: String
    var detail: String? = nil
}

private struct SourceList: View {
    let title: String
    let options: [SourceOption]
    let selected: String
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        let matches = options.filter { option in
            search.isEmpty || option.label.localizedCaseInsensitiveContains(search)
                || option.id.localizedCaseInsensitiveContains(search)
                || option.detail?.localizedCaseInsensitiveContains(search) == true
        }
        List(matches) { option in
            Button {
                choose(option.id)
                dismiss()
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(option.label)
                        if let detail = option.detail, !detail.isEmpty {
                            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    Spacer()
                    if option.id == selected { Image(systemName: "checkmark") }
                }
            }
        }
        .overlay { if matches.isEmpty { ContentUnavailableView("No matching options", systemImage: "magnifyingglass") } }
        .navigationTitle(title)
        .searchable(text: $search)
    }
}

private struct WatcherArgumentFields: View {
    let schema: [String: JSONValue]
    @Binding var text: String
    @State private var raw = false

    private var properties: [String: JSONValue] { schema["properties"]?.objectValue ?? [:] }
    private var required: [String] { schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? [] }
    private var values: [String: JSONValue]? { try? JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8)) }
    private var guided: Bool {
        guard let values, !properties.isEmpty, values.keys.allSatisfy({ properties[$0] != nil }) else { return false }
        return properties.values.allSatisfy { ["string", "integer", "number", "boolean"].contains($0.objectValue?["type"]?.stringValue ?? "") }
            && values.values.allSatisfy { value in
                switch value {
                case .string, .number, .bool: return true
                default: return false
                }
            }
    }

    var body: some View {
        if guided || raw { Toggle("Edit arguments as JSON", isOn: $raw).disabled(raw && !guided) }
        if guided && !raw {
            ForEach(properties.keys.sorted(), id: \.self) { key in
                let field = properties[key]?.objectValue ?? [:]
                let type = field["type"]?.stringValue ?? "string"
                let label = "\(key) (\(required.contains(key) ? "required" : "optional"))"
                let binding = argumentBinding(key, type: type)
                if let options = type == "boolean" ? ["true", "false"] : field["enum"]?.arrayValue?.compactMap(\.stringValue) {
                    Picker(label, selection: binding) {
                        Text(required.contains(key) ? "Choose a value" : "Use tool default").tag("")
                        ForEach(options, id: \.self) { Text($0).tag($0) }
                    }
                } else {
                    LabeledContent(label) {
                        TextField(key, text: binding).multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                }
                if let help = field["description"]?.stringValue { Text(help).font(.footnote).foregroundStyle(.secondary) }
            }
        } else {
            TextField("Function arguments (JSON)", text: $text, axis: .vertical)
                .font(.body.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
            if let values, required.contains(where: { values[$0] == nil }) {
                Button("Insert missing required keys") {
                    var next = values
                    for key in required where next[key] == nil { next[key] = .null }
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    if let data = try? encoder.encode(next) { text = String(decoding: data, as: UTF8.self) }
                }
            }
            ForEach(properties.keys.sorted(), id: \.self) { key in
                Text("\(key) (\(required.contains(key) ? "required" : "optional"))").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func argumentBinding(_ key: String, type: String) -> Binding<String> {
        Binding {
            guard let value = values?[key] else { return "" }
            if let string = value.stringValue { return string }
            return (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        } set: { input in
            var next = values ?? [:]
            if input.isEmpty { next.removeValue(forKey: key) }
            else if type == "boolean" { next[key] = .bool(input == "true") }
            else if ["integer", "number"].contains(type), let number = Double(input), number.isFinite { next[key] = .number(number) }
            else { next[key] = .string(input) }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(next), let json = String(data: data, encoding: .utf8) { text = json }
        }
    }
}
