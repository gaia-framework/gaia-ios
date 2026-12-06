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
    @Binding var functionSchema: [String: JSONValue]

    @State private var functions: [ToolFunction] = []
    @State private var fleet: [ConnectedDevice] = []
    @State private var loadError: String?
    @State private var loading = true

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
            if let loadError {
                Text(loadError).foregroundStyle(.secondary)
                Button("Try again") { Task { await loadSources() } }
                    .disabled(loading)
            }
            if event {
                picker("Device", id: deviceID, options: fleet.map {
                    SourceOption(id: $0.id, label: $0.fleetName, detail: $0.status.capitalized)
                }) { value in
                    guard value != deviceID else { return }
                    deviceID = value
                    source = ""
                    stream = ""
                }
                if let device {
                    if !eventOptions.isEmpty || !source.isEmpty {
                        picker("Advertised event", id: source, options: eventOptions) { value in
                            if source != value { source = value; stream = "" }
                        }
                    }
                    if device.status.lowercased() == "offline" {
                        Text(eventOptions.isEmpty ? "This device is offline. Reconnect it to see its events." : "This device is offline. Live events can arrive when it reconnects.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if eventOptions.isEmpty {
                        Text("This device hasn’t advertised any events.").font(.footnote).foregroundStyle(.secondary)
                    }
                } else if !loading && fleet.isEmpty && loadError == nil {
                    Text("No connected devices are available.").font(.footnote).foregroundStyle(.secondary)
                }
                if !source.isEmpty {
                    TextField("Stream key (optional)", text: $stream).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text("Leave blank to watch every stream for this event.").font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                picker("Function", id: source, options: functions.map { SourceOption(id: $0.name, label: $0.name, detail: $0.description) }) { value in
                    if source != value { source = value; arguments = "{}" }
                }
                if let function {
                    if let description = function.description, !description.isEmpty { Text(description).font(.footnote).foregroundStyle(.secondary) }
                    WatcherArgumentFields(schema: function.parameters ?? [:], text: $arguments).id(source)
                } else if !source.isEmpty {
                    WatcherArgumentFields(schema: [:], text: $arguments).id(source)
                } else if !loading && functions.isEmpty && loadError == nil {
                    Text("No watcher functions are available.").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .onChange(of: function?.parameters ?? [:], initial: true) { _, schema in
            functionSchema = schema
        }
        .task(id: event) { await loadSources() }
    }

    @MainActor private func loadSources() async {
        loading = true
        loadError = nil
        do {
            if event {
                let result = try await devices.listDevices()
                try Task.checkCancellation()
                fleet = result.filter { $0.status.lowercased() != "revoked" }
            } else {
                let result = try await tools.listTools()
                try Task.checkCancellation()
                functions = result.filter { $0.provider == "gaia-framework" }.flatMap(\.functions).sorted { $0.name < $1.name }
            }
        } catch {
            guard !Task.isCancelled else { return }
            loadError = event ? "Couldn’t load devices." : "Couldn’t load functions."
        }
        loading = false
    }

    private func picker(_ title: String, id: String, options: [SourceOption], choose: @escaping (String) -> Void) -> some View {
        NavigationLink {
            SourceList(title: title, options: options, selected: id, choose: choose)
        } label: {
            LabeledContent(title, value: options.first { $0.id == id }?.label ?? (id.isEmpty ? "Choose" : id))
        }
        .disabled(options.isEmpty)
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
                    if option.id == selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                }
            }
            .accessibilityAddTraits(option.id == selected ? .isSelected : [])
        }
        .gaiaReadableListContent()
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
        return properties.values.allSatisfy { property in
            guard let field = property.objectValue, let type = field["type"]?.stringValue,
                  ["string", "integer", "number", "boolean"].contains(type) else { return false }
            if let choices = field["enum"]?.arrayValue {
                return type == "string" && !choices.isEmpty && choices.allSatisfy { $0.stringValue != nil }
            }
            return true
        }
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
                    WatcherLabeledInput(label) {
                        if type == "integer" || type == "number" {
                            WatcherNumberField(label: label, value: binding)
                        } else {
                            TextField(key, text: binding)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                        }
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

/// Keep the visible label outside the input’s accessibility frame so a tap focuses the field at every text size.
struct WatcherLabeledInput<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let label: String
    let stacked: Bool
    let input: Content

    init(_ label: String, stacked: Bool = false, @ViewBuilder input: () -> Content) {
        self.label = label
        self.stacked = stacked
        self.input = input()
    }

    var body: some View {
        let vertical = stacked || typeSize.isAccessibilitySize
        let layout = vertical
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        layout {
            Text(label).fixedSize(horizontal: false, vertical: true).accessibilityHidden(true)
            input
                .multilineTextAlignment(vertical ? .leading : .trailing)
                .accessibilityLabel(label)
        }
    }
}

/// Keep intermediate text (for example "1." or "-") while typing a JSON number.
private struct WatcherNumberField: View {
    let label: String
    @Binding var value: String
    @State private var entry: String
    @FocusState private var focused: Bool

    init(label: String, value: Binding<String>) {
        self.label = label
        _value = value
        _entry = State(initialValue: value.wrappedValue)
    }

    var body: some View {
        TextField(label, text: $entry)
            .focused($focused)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onChange(of: entry) { _, text in value = text }
            .onChange(of: focused) { _, active in if !active { entry = value } }
    }
}

enum WatcherArguments {
    static func validationMessage(for values: [String: JSONValue], schema: [String: JSONValue]) -> String? {
        let required = schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? []
        if let missing = required.first(where: { values[$0] == nil }) { return "Enter a value for \(missing)." }
        let properties = schema["properties"]?.objectValue ?? [:]
        for key in properties.keys.sorted() {
            guard let field = properties[key]?.objectValue, let type = field["type"]?.stringValue,
                  let value = values[key] else { continue }
            switch (type, value) {
            case ("string", .string), ("boolean", .bool), ("number", .number), ("object", .object),
                 ("array", .array), ("null", .null):
                break
            case ("integer", .number(let number)) where number == number.rounded(): break
            case ("integer", _): return "Enter a whole number for \(key)."
            case ("number", _): return "Enter a number for \(key)."
            case ("string", _), ("boolean", _), ("object", _), ("array", _), ("null", _):
                return "Enter a \(type) value for \(key)."
            default: continue
            }
            if let choices = field["enum"]?.arrayValue, !choices.contains(value) {
                return "Choose a listed value for \(key)."
            }
        }
        return nil
    }
}
