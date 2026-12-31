import GaiaSDK
import SwiftUI

public extension EnvironmentValues {
    /// Publish the expanded row without retaining a scroll proxy in every operation.
    @Entry var pendingCodeActivityAnchor: Binding<Namespace.ID?>?
}

/// Only adjacent operations group. Keep public reasoning summaries at their original position.
struct CodeActivityBlock: Identifiable {
    typealias Entry = CodeSession.Activity.Entry
    let id: String
    private(set) var entries: [Entry]
    private(set) var clarification: CodeSession.Clarification?
    private(set) var resolvedAt: Date?
    private(set) var reasoningPosition: Int?
    private(set) var reasoningCount = 0
    var isTool: Bool { entries.first?.kind == "tool" }

    static func visible(_ entry: Entry) -> Bool {
        switch entry.kind {
        case "progress", "tool", "compaction": return true
        case "reasoning": return entry.text.contains { !$0.isWhitespace }
        default: return false
        }
    }

    static func blocks(_ events: [Entry], clarifications: [CodeSession.Clarification] = [],
                       omitted: Bool = false) -> [Self] {
        // Markers refer to the entire turn, including any events outside the retained window.
        var unplaced = Dictionary(uniqueKeysWithValues: clarifications.indices.map {
            ("clarification:\($0)", $0)
        })
        var blocks = [Self]()
        var adjacent = false
        var summaries = [Int]()
        for (offset, event) in events.enumerated() {
            let tool = event.kind == "tool" && event.operation != nil
            if tool && adjacent {
                blocks[blocks.count - 1].entries.append(event)
            } else if event.kind == "clarification" {
                if let id = event.id, let index = unplaced.removeValue(forKey: id) {
                    // Multiple questions can be resolved in a single submission.
                    let grouped = blocks.last?.clarification != nil && blocks.last?.entries.first?.at == event.at
                    blocks.append(Self(id: id, entries: [event], clarification: clarifications[index],
                                       resolvedAt: grouped ? nil : event.timestamp))
                }
            } else if visible(event) {
                let key = event.id ?? "\(offset)-\(event.at)"
                if event.kind == "reasoning" { summaries.append(blocks.count) }
                blocks.append(Self(id: key, entries: [event]))
            }
            adjacent = tool
        }
        // Count only visible summaries within this run. Numbering never
        // changes a block's identity or moves it past another activity.
        for (index, block) in summaries.enumerated() {
            blocks[block].reasoningPosition = index + 1
            blocks[block].reasoningCount = summaries.count
        }
        // Omitted markers precede the retained updates. With no markers on an older
        // server, preserve the replies at the end without inventing event times.
        if !unplaced.isEmpty {
            let missing = unplaced.values.sorted().map { index in
                Self(id: "clarification:\(index)", entries: [], clarification: clarifications[index])
            }
            blocks.insert(contentsOf: missing, at: omitted ? 0 : blocks.count)
        }
        return blocks
    }

    var state: String? {
        ["running", "failed", "stopped", "completed"].first { state in entries.contains { $0.state == state } }
    }

    var summary: String {
        // Preserve byte-distinct paths without allocating a filtered entry array for each verb.
        var edits = Set<Data>()
        var reads = Set<Data>()
        var unnamedEdits = 0
        var unnamedReads = 0
        var checks = 0
        var others = 0
        var editing = false
        var reading = false
        var running = false
        for entry in entries {
            switch entry.operation {
            case "edit", "create":
                if let path = entry.path { edits.insert(Data(path.utf8)) }
                else { unnamedEdits += 1 }
                editing = editing || entry.state == "running"
            case "read":
                if let path = entry.path { reads.insert(Data(path.utf8)) }
                else { unnamedReads += 1 }
                reading = reading || entry.state == "running"
            case "check":
                checks += 1
                running = running || entry.state == "running"
            default:
                others += 1
            }
        }

        var parts = [String]()
        func append(_ count: Int, _ verb: String, _ unit: String) {
            guard count > 0 else { return }
            let action = parts.isEmpty ? verb.capitalized : verb
            parts.append("\(action) \(count == 1 ? "a \(unit)" : "\(count) \(unit)s")")
        }
        append(edits.count + unnamedEdits, editing ? "editing" : "edited", "file")
        append(reads.count + unnamedReads, reading ? "reading" : "read", "file")
        append(checks, running ? "running" : "ran", "command")
        append(others, "used", "tool")
        return parts.joined(separator: ", ")
    }
}

struct CodeToolGroup: View {
    let block: CodeActivityBlock
    let load: CodeDetailLoader?
    let openFile: ((String) -> Void)?
    @Binding var expanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if block.entries.count > 1 {
                Button { expanded.toggle() } label: {
                    HStack(alignment: .center, spacing: 7) {
                        ToolStatus(state: block.state)
                            .accessibilityHidden(true)
                        Text(verbatim: block.summary).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        ActivityChevron(expanded: expanded)
                    }
                    .frame(maxWidth: .infinity, minHeight: activityHitHeight, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("code.run.tools")
                .accessibilityValue([block.state?.capitalized, expanded ? "Expanded" : "Collapsed"]
                    .compactMap { $0 }.joined(separator: ", "))
            }
            if expanded || block.entries.count == 1 {
                ForEach(block.entries.indices, id: \.self) { index in
                    let entry = block.entries[index]
                    CodeToolRow(entry: entry, load: load, openFile: openFile)
                        .id(entry.id ?? "\(index)-\(entry.at)")
                }
                .padding(.leading, block.entries.count > 1 ? 10 : 0)
            }
        }
        .font(.callout)
        .textSelection(.disabled)
        .buttonStyle(.plain)
    }
}

private struct ToolStatus: View {
    let state: String?

    var body: some View {
        switch state {
        case "running":
            ProgressView().controlSize(.small).accessibilityLabel("Running")
        case "failed":
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).accessibilityLabel("Failed")
        case "stopped":
            Image(systemName: "stop.circle").foregroundStyle(.secondary).accessibilityLabel("Stopped")
        case "completed":
            Image(systemName: "checkmark.circle").foregroundStyle(.secondary).accessibilityLabel("Completed")
        default:
            Image(systemName: "terminal").foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }
}

typealias CodeDetailLoader = (CodeSession.Activity.Entry) async throws -> CodeSession.Activity.Detail

private struct CodeToolRow: View {
    let entry: CodeSession.Activity.Entry
    let load: CodeDetailLoader?
    let openFile: ((String) -> Void)?
    @State private var expanded = false
    @Namespace private var anchor
    @Environment(\.pendingCodeActivityAnchor) private var pendingAnchor

    var body: some View {
        let disclosure = entry.detailID != nil && load != nil
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 8) {
                if disclosure {
                    Button { expanded.toggle() } label: {
                        HStack(alignment: .center, spacing: 8) {
                            label
                            if entry.path == nil { Spacer(minLength: 0) }
                            ActivityChevron(expanded: expanded)
                        }
                        .frame(maxWidth: .infinity, minHeight: activityHitHeight, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .multilineTextAlignment(.leading)
                    .accessibilityIdentifier(entry.command != nil ? "code.run.output" : "code.run.patch")
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                    .id(anchor)
                } else {
                    label
                    if entry.path == nil { Spacer(minLength: 0) }
                }
                if let command = entry.command, !command.isEmpty {
                    CodeCopyButton(text: command, title: "Copy command")
                }
                if let openFile, let path = entry.path, entry.operation != "list", CodeDebugger.validPath(path) {
                    Button { openFile(path) } label: {
                        Image(systemName: "arrow.up.right.square")
                            .frame(minWidth: activityHitHeight, minHeight: activityHitHeight)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(Text("Open \(path)"))
                    .help("Open \(path)")
                    .foregroundStyle(.tint)
                }
            }
            if disclosure, expanded, let load {
                CodeToolDetail(entry: entry, load: load, reveal: { pendingAnchor?.wrappedValue = anchor })
                    .id(entry.detailID)
            }
        }
    }

    @ViewBuilder private var label: some View {
        ToolStatus(state: entry.state)
        if let command = entry.command, !command.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.state == "running" ? "Running" : "Command").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: command)
                    .font(.callout.monospaced())
                    .lineLimit(expanded || entry.detailID == nil ? nil : 2)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if let path = entry.path, !path.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(action).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: path).lineLimit(2).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                if let added = entry.additions { Text("+\(added)").foregroundStyle(.green) }
                if let removed = entry.deletions { Text("−\(removed)").foregroundStyle(.red) }
            }
            .font(.caption.monospacedDigit().weight(.semibold)).fixedSize()
        } else {
            Text(verbatim: entry.text)
        }
        if entry.state == "failed" || entry.state == "stopped" {
            Text(entry.state == "failed" ? "Failed" : "Stopped").font(.caption.weight(.semibold))
                .foregroundStyle(entry.state == "failed" ? Color.red : .secondary)
        }
    }

    private var action: String {
        let running = entry.state == "running"
        switch entry.operation {
        case "edit": return running ? "Editing" : "Edited"
        case "create": return running ? "Creating" : "Created"
        case "read": return running ? "Reading" : "Read"
        case "list": return running ? "Listing" : "Listed"
        case "diff": return running ? "Comparing" : "Compared"
        default: return entry.operation?.capitalized ?? "File"
        }
    }
}
