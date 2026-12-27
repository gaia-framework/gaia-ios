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
        var start = message.startIndex
        var cursor = start
        var fence: (marker: Substring, language: String, body: String.Index)?

        func append(_ source: Substring, language: String? = nil, literal: Bool = false) {
            let text = language == nil && !literal
                ? source.trimmingCharacters(in: .newlines)
                : String(source)
            guard !text.isEmpty else { return }

            var content = AttributedString(text)
            if language == nil, !literal, text.utf8.count <= 32_768 {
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

        // Slice the source directly. CRLF is a single Swift Character, so removing the
        // delimiter line break never normalizes mixed line endings or strips blank lines.
        while cursor < message.endIndex {
            if Task.isCancelled { return [] }
            let begin = cursor
            let end = message[cursor...].firstIndex(where: \.isNewline) ?? message.endIndex
            cursor = end < message.endIndex ? message.index(after: end) : end
            let line = message[begin..<end].drop(while: { $0 == " " || $0 == "\t" })
            guard let initial = line.first, initial == "\u{60}" || initial == "~" else { continue }

            let marker = line.prefix(while: { $0 == initial })
            guard marker.count >= 3 else { continue }
            let info = line[marker.endIndex...]
            if let open = fence {
                guard marker.starts(with: open.marker), info.allSatisfy(\.isWhitespace) else { continue }

                let body = message[open.body..<begin]
                append(body.dropLast(body.last?.isNewline == true ? 1 : 0), language: open.language)
                start = cursor
                fence = nil
            } else {
                guard initial != "\u{60}" || !info.contains(initial) else { continue }
                append(message[start..<begin])
                start = begin
                let language = String(info.trimmingCharacters(in: .whitespaces).prefix(40))
                fence = (marker, language, cursor)
            }
        }

        // Keep a streaming or malformed fence intact until its closing line arrives.
        append(message[start...], literal: fence != nil)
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
                            Text(block.content).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                    }
                }
            } else {
                Text(verbatim: text).textSelection(.enabled)
            }
        }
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
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var wrapOverride: Bool?

    // A side-by-side iPad workspace can have a phone-width conversation
    // without a compact size class. Respect a manual choice across resizes.
    @State private var narrow = false
    @ScaledMetric(relativeTo: .callout) private var wrapThreshold: CGFloat = 460

    private var wraps: Bool { wrapOverride ?? (narrow || width == .compact || typeSize.isAccessibilitySize) }

    private func header(iconsOnly: Bool) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: language.isEmpty ? "Code" : language)
                .font(.caption.monospaced().weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            let wrapTitle = wraps ? "Show full lines" : "Wrap lines"
            Button { wrapOverride = !wraps } label: {
                action(wrapTitle, icon: wraps ? "arrow.left.and.right" : "return",
                       iconsOnly: iconsOnly)
            }
            .accessibilityLabel(Text(wrapTitle))
            .accessibilityValue(wraps ? "Wrapped" : "Horizontal scrolling")
            .help(wrapTitle)
            Button {
                #if os(macOS)
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(code, forType: .string)
                #else
                UIPasteboard.general.string = code
                copied = true
                #endif
            } label: {
                action(copied ? "Copied" : "Copy code", icon: copied ? "checkmark" : "doc.on.doc",
                       iconsOnly: iconsOnly)
            }
            .accessibilityLabel(copied ? "Copied" : "Copy code")
            .help("Copy code")
        }
        .textSelection(.disabled)
        .buttonStyle(.plain)
        .font(.callout)
    }

    private func action(_ title: String, icon: String, iconsOnly: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
            if !iconsOnly { Text(title) }
        }
        .fixedSize()
        #if os(iOS)
        .frame(minWidth: 44, minHeight: 44)
        #endif
        .foregroundStyle(.tint)
        .contentShape(Rectangle())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            header(iconsOnly: narrow || width == .compact || typeSize.isAccessibilitySize)
            Divider()
            Group {
                if wraps {
                    Text(verbatim: code).fixedSize(horizontal: false, vertical: true)
                } else {
                    ScrollView(.horizontal) {
                        Text(verbatim: code).fixedSize()
                    }
                }
            }
            .textSelection(.enabled)
            .font(.callout.monospaced())
            .padding(.bottom, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
        .onGeometryChange(for: Bool.self) { [wrapThreshold] proxy in
            proxy.size.width < wrapThreshold
        } action: { narrow = $0 }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
        .onChange(of: code) { copied = false }
    }
}
