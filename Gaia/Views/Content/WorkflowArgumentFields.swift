import GaiaSDK
import SwiftUI

struct WorkflowResourceSlots: View {
    @Binding var resources: [String: JSONValue]
    let service: WorkflowsService

    @State private var name = ""
    @State private var kind = "device"
    @State private var resource = ""
    @State private var provider = "google"

    var body: some View {
        ForEach(resources.keys.sorted(), id: \.self) { key in
            DisclosureGroup(key) {
                Text(resources[key]?.objectValue?["resourceId"]?.stringValue ?? "").textSelection(.enabled)
                Button("Remove slot", role: .destructive) { resources.removeValue(forKey: key) }
            }
        }
        TextField("Slot name", text: $name).textInputAutocapitalization(.never)
        Picker("Resource kind", selection: $kind) {
            Text("Device").tag("device")
            Text("Account").tag("account")
        }
        .onChange(of: kind) { _, _ in resource = "" }
        if kind == "device" {
            WorkflowRemotePicker(title: "Trusted device", selection: resource, scope: "devices", load: {
                try await service.availableDevices().map { .init(id: $0.id, label: $0.fleetName, detail: $0.id) }
            }) { if let item = $0 { resource = item.id } }
        } else {
            Picker("Account provider", selection: $provider) {
                Text("GitHub installation").tag("github-installation")
                Text("Spotify").tag("spotify-account")
                Text("MCP endpoint").tag("mcp-connection")
                Text("Google").tag("google")
                Text("Microsoft").tag("microsoft")
                Text("Other registration").tag("other")
            }
            .onChange(of: provider) { _, _ in resource = "" }
            if provider == "other" {
                TextField("Registered account ID", text: $resource).textInputAutocapitalization(.never)
            } else {
                WorkflowRemotePicker(title: "Connected account", selection: resource, scope: provider, load: {
                    try await service.availableAccounts(provider: provider).map {
                        .init(id: $0.id, label: $0.label, detail: $0.id)
                    }
                }) { if let item = $0 { resource = item.id } }
            }
        }
        Button(resources[name] == nil ? "Add slot" : "Update slot") {
            var binding = resources[name]?.objectValue ?? [:]
            binding["kind"] = .string(kind)
            binding["resourceId"] = .string(resource)
            resources[name] = .object(binding)
            name = ""
            resource = ""
        }
        .disabled(name.isEmpty || name.hasPrefix("slot:") || resource.isEmpty)
    }
}

struct WorkflowArgumentFields: View {
    let schema: JSONValue?
    let inputSchema: JSONValue?
    let prior: [String: JSONValue]
    let arguments: [String: JSONValue]
    let change: ([String: JSONValue]) -> Void

    @State private var custom = ""

    private var properties: [String: JSONValue] { schema?.objectValue?["properties"]?.objectValue ?? [:] }

    var body: some View {
        let required = Set(schema?.objectValue?["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        ForEach(Set(properties.keys).union(arguments.keys).sorted(), id: \.self) { name in
            DisclosureGroup(name + (required.contains(name) ? " (required)" : " (optional)")) {
                if let expression = arguments[name] {
                    WorkflowValueMapping(
                        schema: properties[name], inputSchema: inputSchema, prior: prior, value: expression
                    ) { result in
                        var args = arguments
                        args[name] = result
                        change(args)
                    }
                    Button("Remove \(name)", role: .destructive) {
                        var args = arguments
                        args.removeValue(forKey: name)
                        change(args)
                    }
                } else {
                    Button("Set \(name)") {
                        var args = arguments
                        args[name] = .object(["literal": WorkflowValueMapping.defaultValue(properties[name])])
                        change(args)
                    }
                }
            }
        }
        HStack {
            TextField("Additional argument", text: $custom).textInputAutocapitalization(.never)
            Button("Add") {
                var args = arguments
                args[custom] = .object(["literal": .string("")])
                change(args)
                custom = ""
            }.disabled(custom.isEmpty || arguments[custom] != nil)
        }
    }
}

struct WorkflowValueMapping: View {
    let schema: JSONValue?
    let inputSchema: JSONValue?
    let prior: [String: JSONValue]
    let value: JSONValue
    let change: (JSONValue) -> Void

    @State private var json = ""
    @State private var error: String?
    @State private var advanced = false

    private var literal: JSONValue { value.objectValue?["literal"] ?? .null }
    private var type: String { schema?.objectValue?["type"]?.stringValue ?? "json" }
    private var mode: String {
        advanced || value.objectValue?["op"] != nil
            ? "expression" : value.objectValue?["from"]?.stringValue ?? "literal"
    }

    static func defaultValue(_ schema: JSONValue?) -> JSONValue {
        if let item = schema?.objectValue?["enum"]?.arrayValue?.first { return item }
        switch schema?.objectValue?["type"]?.stringValue {
        case "number", "integer": return .number(0)
        case "boolean": return .bool(false)
        case "object": return .object([:])
        case "array": return .array([])
        case "null": return .null
        default: return .string("")
        }
    }

    var body: some View {
        if let detail = schema?.objectValue?["description"]?.stringValue { Text(detail).font(.caption) }
        Picker("Value source", selection: Binding(get: { mode }, set: setMode)) {
            Text("Literal · \(type)").tag("literal")
            Text("Execution input").tag("input")
            if !prior.isEmpty || mode == "step" { Text("Prior step").tag("step") }
            Text("Expression JSON").tag("expression")
        }
        switch mode {
        case "literal": literalField
        case "expression": jsonField
        default: sourceFields
        }
        if let error { Text(error).foregroundStyle(.red) }
    }

    @ViewBuilder private var literalField: some View {
        if let choices = schema?.objectValue?["enum"]?.arrayValue, !choices.isEmpty {
            Picker(
                "Allowed value",
                selection: Binding(
                    get: { choices.firstIndex(of: literal) ?? -1 },
                    set: { index in
                        if choices.indices.contains(index) { setLiteral(choices[index]) }
                    })
            ) {
                ForEach(choices.indices, id: \.self) { index in
                    Text(choices[index].stringValue ?? formattedJSON(choices[index])).tag(index)
                }
            }
        } else if type == "boolean" {
            Toggle("True", isOn: Binding(get: { literal.boolValue == true }, set: { setLiteral(.bool($0)) }))
        } else if type == "string" {
            TextField("Text value", text: Binding(get: { literal.stringValue ?? "" }, set: { setLiteral(.string($0)) }))
        } else {
            jsonField
        }
    }

    private var jsonField: some View {
        VStack(alignment: .leading) {
            TextEditor(text: $json).font(.body.monospaced()).frame(minHeight: 65)
            Button("Apply value") {
                do {
                    let parsed = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
                    if mode == "expression" { change(parsed) } else { setLiteral(parsed) }
                    error = nil
                } catch { self.error = error.localizedDescription }
            }
        }
        .onAppear { json = formattedJSON(mode == "expression" ? value : literal) }
        .onChange(of: value) { _, new in json = formattedJSON(mode == "expression" ? new : literal) }
    }

    @ViewBuilder private var sourceFields: some View {
        let node = value.objectValue?["nodeId"]?.stringValue ?? ""
        if mode == "step" {
            Picker(
                "Source step",
                selection: Binding(
                    get: { node },
                    set: { source in
                        change(.object(["from": .string("step"), "nodeId": .string(source)]))
                    })
            ) {
                ForEach(prior.keys.sorted(), id: \.self) { Text($0).tag($0) }
            }
        }
        let path = value.objectValue?["path"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let schema = mode == "input" ? inputSchema : prior[node]
        let available = Self.paths(schema)
        if !available.isEmpty {
            Menu("Choose a typed field") {
                ForEach(available, id: \.self) { item in
                    Button(item.path.joined(separator: ".") + " · " + item.type) { setPath(item.path) }
                }
            }
        }
        TextField(
            "Field path",
            text: Binding(
                get: { path.joined(separator: ".") },
                set: { new in
                    setPath(new.isEmpty ? [] : new.components(separatedBy: "."))
                })
        ).textInputAutocapitalization(.never)
    }

    private struct FieldPath: Hashable {
        let path: [String]
        let type: String
    }

    private static func paths(_ schema: JSONValue?, prefix: [String] = []) -> [FieldPath] {
        guard prefix.count < 8, let properties = schema?.objectValue?["properties"]?.objectValue else { return [] }
        return properties.keys.sorted().flatMap { key -> [FieldPath] in
            let next = prefix + [key]
            return [FieldPath(path: next, type: properties[key]?.objectValue?["type"]?.stringValue ?? "value")]
                + paths(properties[key], prefix: next)
        }
    }

    private func setMode(_ choice: String) {
        advanced = choice == "expression"
        error = nil
        switch choice {
        case "literal": setLiteral(Self.defaultValue(schema))
        case "input": change(.object(["from": .string("input")]))
        case "step":
            if let id = prior.keys.sorted().first { change(.object(["from": .string("step"), "nodeId": .string(id)])) }
        default: json = formattedJSON(value)
        }
    }

    private func setPath(_ path: [String]) {
        var expression = value.objectValue ?? [:]
        if path.isEmpty {
            expression.removeValue(forKey: "path")
        } else {
            expression["path"] = .array(path.map(JSONValue.string))
        }
        change(.object(expression))
    }

    private func setLiteral(_ item: JSONValue) {
        change(.object(["literal": item]))
    }
}
