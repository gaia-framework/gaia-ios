import SwiftUI

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

/// Never load attachments, evaluate HTML or open a URL to render an answer.
struct MessageBlock: Identifiable, Sendable {
    let id: Int
    let content: AttributedString
    let source: String
    let language: String?
    var summary: PullRequestSummary?

    /// Use the same paragraph rhythm for normal replies and tables. Preserve
    /// soft breaks and indentation, and keep long output in one bounded view.
    private static func paragraphs(_ text: String) -> [String] {
        var result: [String] = []
        var lines: [Substring] = []
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if !line.allSatisfy(\.isWhitespace) {
                lines.append(line)
            } else if !lines.isEmpty {
                if result.count == 127 { return [text] }
                result.append(lines.joined(separator: "\n"))
                lines.removeAll(keepingCapacity: true)
            }
        }
        if !lines.isEmpty { result.append(lines.joined(separator: "\n")) }
        return result
    }

    static func parse(_ message: String, verified: Set<URL> = []) -> [MessageBlock] {
        var result: [MessageBlock] = []
        var start = message.startIndex
        var cursor = start
        var fence: (marker: Substring, language: String, body: String.Index)?

        func append(_ source: Substring, language: String? = nil, literal: Bool = false) {
            let text = language == nil && !literal
                ? source.trimmingCharacters(in: .newlines)
                : String(source)
            guard !text.isEmpty else { return }
            if language == nil, !literal, text.utf8.count <= 32_768 {
                for paragraph in paragraphs(text) {
                    if Task.isCancelled { return }
                    appendParagraph(paragraph)
                }
            } else {
                result.append(MessageBlock(id: result.count, content: AttributedString(text),
                                           source: text, language: language))
            }
        }

        func appendParagraph(_ text: String) {
            if !verified.isEmpty, text.contains("|") {
                if let summary = PullRequestSummary(text, verified: verified) {
                    result.append(MessageBlock(id: result.count, content: AttributedString(text), source: text,
                                               language: nil, summary: summary))
                    return
                }
            }
            let content = inlineText(text, verified: verified)
            result.append(MessageBlock(id: result.count, content: content, source: text, language: nil))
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

    private static func inlineText(_ text: String, verified: Set<URL>) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        guard var formatted = try? AttributedString(markdown: text, options: options) else {
            return AttributedString(text)
        }
        let links = formatted.runs.compactMap { run -> (Range<AttributedString.Index>, URL)? in
            guard let url = run.link, verified.contains(url) else { return nil }
            let label = String(formatted[run.range].characters)
            let number = "#\(url.lastPathComponent)"
            let repo = url.pathComponents.dropFirst().prefix(2).joined(separator: "/")
            guard label == number || label == "\(repo) \(number)" else { return nil }
            return (run.range, url)
        }
        formatted.link = nil
        formatted.imageURL = nil
        for (range, url) in links { formatted[range].link = url }
        return formatted
    }
}

/// A shared, read-only answer surface for the paired and Assistant clients.
public struct CodeMessage: View {
    private let text: String
    @Environment(\.verifiedPullRequests) private var verified
    private struct Source: Equatable {
        let text: String
        let verified: Set<URL>
    }
    @State private var rendered: (source: Source, blocks: [MessageBlock])?

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        let source = Source(text: text, verified: verified)
        Group {
            if let rendered, rendered.source == source {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(rendered.blocks) { block in
                        if let language = block.language {
                            CodeSnippet(language: language, code: block.source)
                        } else if let summary = block.summary {
                            PullRequestSummaryView(summary: summary)
                        } else {
                            Text(block.content)
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                }
            } else {
                Text(verbatim: text).textSelection(.enabled)
            }
        }
        .task(id: source) {
            guard rendered?.source != source else { return }
            let task = Task.detached(priority: .userInitiated) {
                MessageBlock.parse(source.text, verified: source.verified)
            }
            let blocks = await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
            guard !Task.isCancelled else { return }
            rendered = (source, blocks)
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
