import SwiftUI

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

/// Parse untrusted agent text as text only. Never run a link, fetch an
/// attachment, evaluate HTML or execute code to display an answer.
struct MessageBlock: Identifiable, Sendable {
    let id: Int
    let content: AttributedString
    let source: String
    let language: String?

    static func parse(_ message: String) -> [MessageBlock] {
        var result: [MessageBlock] = []
        var lines: [String] = []
        var fence: String?
        var language: String?

        func append() {
            let raw = lines.joined(separator: "\n")
            let text = language == nil ? raw.trimmingCharacters(in: .newlines) : raw
            lines.removeAll(keepingCapacity: true)
            guard !text.isEmpty else { return }
            var content = AttributedString(text)
            if language == nil, text.utf8.count <= 32_768 {
                let options = AttributedString.MarkdownParsingOptions(
                    interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
                if var formatted = try? AttributedString(markdown: text, options: options) {
                    formatted.link = nil
                    formatted.imageURL = nil
                    content = formatted
                }
            }
            result.append(MessageBlock(id: result.count, content: content, source: text, language: language))
        }

        for line in message.components(separatedBy: "\n") {
            if Task.isCancelled { return [] }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let marker = fence {
                if trimmed.count >= marker.count, trimmed.allSatisfy({ $0 == marker.first }) {
                    append()
                    fence = nil
                    language = nil
                } else {
                    lines.append(line)
                }
            } else if let initial = trimmed.first, initial == "\u{60}" || initial == "~",
                trimmed.prefix(while: { $0 == initial }).count >= 3
            {
                append()
                let marker = trimmed.prefix(while: { $0 == initial })
                fence = String(marker)
                language = String(trimmed.dropFirst(marker.count).trimmingCharacters(in: .whitespaces).prefix(40))
            } else {
                lines.append(line)
            }
        }
        append()
        return result
    }
}

/// A shared, read-only answer surface for the paired and Assistant clients.
public struct CodeMessage: View {
    private let text: String
    @State private var rendered: (source: String, blocks: [MessageBlock])?

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        Group {
            if let rendered, rendered.source == text {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(rendered.blocks) { block in
                        if let language = block.language {
                            CodeSnippet(language: language, code: block.source)
                        } else {
                            Text(block.content).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } else {
                Text(verbatim: text)
            }
        }
        .textSelection(.enabled)
        .task(id: text) {
            guard rendered?.source != text else { return }
            let task = Task.detached(priority: .userInitiated) { [text] in MessageBlock.parse(text) }
            let blocks = await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
            guard !Task.isCancelled else { return }
            rendered = (text, blocks)
        }
    }
}

private struct CodeSnippet: View {
    let language: String
    let code: String
    @State private var copied = false
    @State private var wraps = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(verbatim: language.isEmpty ? "Code" : language)
                    .font(.caption.monospaced().weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                Button(wraps ? "Show full lines" : "Wrap lines", systemImage: wraps ? "arrow.left.and.right" : "return")
                {
                    wraps.toggle()
                }
                .buttonStyle(.borderless)
                .labelStyle(.iconOnly)
                .accessibilityValue(wraps ? "Wrapped" : "Horizontal scrolling")
                .help(wraps ? "Show full lines" : "Wrap lines")
                #if os(iOS)
                    .frame(minWidth: 44, minHeight: 44)
                #endif
                Button(copied ? "Copied" : "Copy code", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    #if os(macOS)
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(code, forType: .string)
                    #else
                        UIPasteboard.general.string = code
                        copied = true
                    #endif
                }
                .buttonStyle(.borderless)
                .help("Copy code")
                .font(.callout)
                #if os(iOS)
                    .frame(minHeight: 44)
                #endif
            }
            Group {
                if wraps {
                    Text(verbatim: code).fixedSize(horizontal: false, vertical: true)
                } else {
                    ScrollView(.horizontal) {
                        Text(verbatim: code).fixedSize()
                    }
                }
            }
            .font(.callout.monospaced())
            .padding(.bottom, 6)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
        .onChange(of: code) { copied = false }
    }
}
