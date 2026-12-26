import GaiaSDK
import SwiftUI

/// Preserve the raw boundaries between tool calls, including hidden reasoning and compaction events.
struct CodeActivityBlock: Identifiable {
    typealias Entry = CodeSession.Activity.Entry
    let id: String
    private(set) var entries: [Entry]
    var isTool: Bool { entries.first?.kind == "tool" }

    static func blocks(_ events: [Entry]) -> [Self] {
        var blocks = [Self]()
        var adjacent = false
        for (offset, event) in events.enumerated() {
            let tool = event.kind == "tool" && event.operation != nil
            if tool && adjacent {
                blocks[blocks.count - 1].entries.append(event)
            } else if event.kind == "progress" || event.kind == "tool" {
                let key = event.id ?? "\(offset)-\(event.at)"
                blocks.append(Self(id: key, entries: [event]))
            }
            adjacent = tool
        }
        return blocks
    }

    var state: String? {
        ["running", "failed", "stopped", "completed"].first { state in entries.contains { $0.state == state } }
    }

    var summary: String {
        let edits = entries.filter { $0.operation == "edit" || $0.operation == "create" }
        let reads = entries.filter { $0.operation == "read" }
        let checks = entries.filter { $0.operation == "check" }
        let others = entries.count - edits.count - reads.count - checks.count
        func files(_ group: [Entry]) -> Int {
            Set(group.compactMap { $0.path.map { Data($0.utf8) } }).count + group.filter { $0.path == nil }.count
        }
        var parts = [String]()
        func append(_ count: Int, _ verb: String, _ unit: String) {
            guard count > 0 else { return }
            let action = parts.isEmpty ? verb.capitalized : verb
            parts.append("\(action) \(count == 1 ? "a \(unit)" : "\(count) \(unit)s")")
        }
        append(files(edits), edits.contains { $0.state == "running" } ? "editing" : "edited", "file")
        append(files(reads), reads.contains { $0.state == "running" } ? "reading" : "read", "file")
        append(checks.count, checks.contains { $0.state == "running" } ? "running" : "ran", "command")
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
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("code.run.tools")
                .accessibilityActivationPoint(.center)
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

    var body: some View {
        let disclosure = entry.detailID != nil && load != nil
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 8) {
                if disclosure {
                    Button { expanded.toggle() } label: {
                        HStack(alignment: .center, spacing: 8) {
                            label
                            if entry.path == nil { Spacer(minLength: 0) }
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .multilineTextAlignment(.leading)
                    .accessibilityIdentifier(entry.command != nil ? "code.run.output" : "code.run.patch")
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                } else {
                    label
                    if entry.path == nil { Spacer(minLength: 0) }
                }
                if let command = entry.command, !command.isEmpty {
                    CodeCopyButton(text: command, title: "Copy command")
                }
                if let openFile, let path = entry.path, entry.operation != "list", CodeDebugger.validPath(path) {
                    Button { openFile(path) } label: {
                        Image(systemName: "arrow.up.right.square").frame(minWidth: 32, minHeight: 34)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(Text("Open \(path)"))
                    .help("Open \(path)")
                    .foregroundStyle(.tint)
                }
            }
            if disclosure, expanded, let load {
                CodeToolDetail(entry: entry, load: load)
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
