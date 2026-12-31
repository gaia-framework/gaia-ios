import Foundation
import GaiaSDK

/// Only GAIA's sanitized result envelope is renderable. The model cannot supply
/// SwiftUI views, Markdown links, action names, URLs, or data binding paths.
struct InteractiveAnswer: Equatable {
    struct Item: Encodable, Equatable {
        let label: String
        let value: String
        let detail: String

        var line: String {
            [label, value, detail].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    enum Kind: String, Encodable {
        case column, row, grid, card, tabs, accordion
        case slider, input, checkbox, options, select, date
        case metric, progress, line, pie, table, bars, timeline, diagram
        case image, media, button, tasks, workflows, devices, approvals
        case heading, text, markdown, icon, badge, divider, checklist, quiz, comparison

        var container: Bool { [.column, .row, .grid, .card, .tabs, .accordion].contains(self) }
        var control: Bool { [.slider, .input, .checkbox, .options, .select, .date].contains(self) }
        var savedChoice: Bool { [.checkbox, .slider, .select, .options, .checklist].contains(self) }
    }

    struct Node: Encodable, Identifiable, Equatable {
        let id: String
        let parent: String
        let kind: Kind
        let label: String
        let value: String
        let items: [Item]

        var initialValue: String {
            switch kind {
            case .options, .select:
                return items.contains { $0.value == value } ? value : items.first?.value ?? ""
            case .slider:
                return SliderConfig(value).map { InteractiveAnswer.number($0.initial) } ?? ""
            default:
                return value
            }
        }
    }

    struct SliderConfig {
        let initial: Double
        let minimum: Double
        let maximum: Double
        let step: Double

        init?(_ string: String) {
            let fields = string.components(separatedBy: "|")
            let numbers = fields.compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            guard fields.count == 4, numbers.count == 4, numbers.allSatisfy(\.isFinite) else { return nil }
            (initial, minimum, maximum, step) = (numbers[0], numbers[1], numbers[2], numbers[3])
            // Keep SwiftUI's discrete slider conversions in a representable range.
            let ticks = (maximum - minimum) / step
            guard minimum < maximum, initial >= minimum, initial <= maximum,
                  step > 0, ticks.isFinite, ticks >= 1 - 1e-7, ticks <= 1_000_000 + 1e-7 else { return nil }
        }
    }

    let version: Int
    let title: String
    let revises: Bool
    let nodes: [Node]
    let bytes: Int
    var controls: [Node] { nodes.filter { $0.kind.savedChoice } }
    var itemCount: Int { nodes.reduce(0) { $0 + $1.items.count } }

    private static let reserved: Set<String> = [
        "root", "prototype", "constructor", "hasOwnProperty", "isPrototypeOf",
        "propertyIsEnumerable", "toLocaleString", "toString", "valueOf"
    ]

    static func validName(_ id: String) -> Bool {
        !reserved.contains(id) && id.utf8.count <= 40
            && id.range(of: #"^[a-zA-Z][a-zA-Z0-9_]*\z"#, options: .regularExpression) != nil
    }

    static func parse(_ result: JSONValue?) -> Self? {
        guard let envelope = result?.objectValue,
              ["redactions", "collapsed"].allSatisfy({ envelope[$0] == nil || envelope[$0]?.arrayValue?.isEmpty == true }),
              let value = envelope["value"], let root = value.objectValue,
              case .number(let version) = root["version"], version == 1 || version == 2 else { return nil }
        let legacy = version == 1
        let revises = !legacy && root["revises"]?.stringValue == "previous"
        guard root.count == (revises ? 4 : 3),
              let title = root["title"]?.bounded(90, trim: true), !title.isEmpty,
              let entries = root[legacy ? "sections" : "nodes"]?.arrayValue,
              !entries.isEmpty, entries.count <= (legacy ? 4 : 48) else { return nil }

        var nodes: [Node] = []
        var ids = Set<String>()
        var depths = ["": 0]
        var itemCount = 0
        for (index, entry) in entries.enumerated() {
            guard let fields = entry.objectValue, fields.count == (legacy ? 3 : 6),
                  let kindName = fields["kind"]?.bounded(16), let kind = Kind(rawValue: kindName),
                  let label = fields[legacy ? "heading" : "label"]?.bounded(legacy ? 90 : 140, trim: legacy),
                  let items = fields["items"]?.arrayValue, items.count <= (legacy ? 8 : 16) else { return nil }
            itemCount += items.count
            guard itemCount <= (legacy ? 24 : 130) else { return nil }
            let parsed = items.compactMap { item -> Item? in
                guard let object = item.objectValue, object.count == 3,
                      let label = object["label"]?.bounded(legacy ? 100 : 140, trim: legacy), !label.isEmpty,
                      let value = object["value"]?.bounded(legacy ? 48 : 180, trim: legacy),
                      let detail = object["detail"]?.bounded(legacy ? 180 : 360, trim: legacy) else { return nil }
                return Item(label: label, value: value, detail: detail)
            }
            guard parsed.count == items.count else { return nil }
            if legacy {
                guard !label.isEmpty, items.count >= 2, parsed.allSatisfy({ $0.legacyValid(kind) }) else { return nil }
                nodes.append(Node(id: "section\(index)", parent: "", kind: kind, label: label, value: "", items: parsed))
            } else {
                guard kind != .comparison, let id = fields["id"]?.bounded(40), validName(id), ids.insert(id).inserted,
                      let parent = fields["parent"]?.bounded(40), let depth = depths[parent], depth < 6,
                      let value = fields["value"]?.bounded(700) else { return nil }
                if kind.container { depths[id] = depth + 1 }
                if kind == .slider && SliderConfig(value) == nil { return nil }
                let requiresItems: [Kind] = [.quiz, .checklist, .options, .select, .timeline, .table, .diagram, .bars, .line, .pie]
                if items.isEmpty && (requiresItems.contains(kind) || (kind == .button && value == "create_tasks")) { return nil }
                nodes.append(Node(id: id, parent: parent, kind: kind, label: label, value: value, items: parsed))
            }
        }
        // Encode only after bounding every field, depth and array count.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let size = try? encoder.encode(value).count, size <= (legacy ? 10 : 24) * 1024 else { return nil }
        return Self(version: Int(version), title: title, revises: revises, nodes: nodes, bytes: size)
    }

    private var independent: Bool {
        guard version == 2, let references = Self.references else { return false }
        let ids = Set(nodes.map(\.id))
        func isLocal(_ string: String) -> Bool {
            references.matches(in: string, range: NSRange(string.startIndex..., in: string)).allSatisfy {
                ids.contains((string as NSString).substring(with: $0.range(at: 1)))
            }
        }
        return nodes.allSatisfy { node in
            let strings = [node.label, node.value] + node.items.flatMap { [$0.label, $0.value, $0.detail] }
            return strings.allSatisfy(isLocal)
        }
    }

    func appending(_ next: Self) -> Self? {
        guard title == next.title, !next.revises, independent, next.independent,
              nodes.count + next.nodes.count <= 48, itemCount + next.itemCount <= 130,
              Set(nodes.map(\.id)).isDisjoint(with: next.nodes.map(\.id)) else { return nil }
        // Account for one shared document header and the comma between node arrays.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let combined = nodes + next.nodes
        guard let oldBytes = try? encoder.encode(nodes).count, let newBytes = try? encoder.encode(combined).count,
              bytes - oldBytes + newBytes <= 24 * 1024 else { return nil }
        return Self(version: 2, title: title, revises: revises, nodes: combined, bytes: bytes - oldBytes + newBytes)
    }
}

private extension JSONValue {
    func bounded(_ length: Int, trim: Bool = false) -> String? {
        guard case .string(let source) = self, source.utf16.count <= 700 else { return nil }
        let text = trim ? source.trimmingCharacters(in: .whitespacesAndNewlines) : source
        return text.utf16.count <= length ? text : nil
    }
}

private extension InteractiveAnswer.Item {
    func legacyValid(_ kind: InteractiveAnswer.Kind) -> Bool {
        switch kind {
        case .bars: return value.range(of: #"^[0-9]+(?:\.[0-9]+)?\z"#, options: .regularExpression) != nil
        case .quiz: return value.isEmpty && !detail.isEmpty
        case .comparison: return !value.isEmpty && !detail.isEmpty
        case .checklist: return value.isEmpty
        default: return false
        }
    }
}
