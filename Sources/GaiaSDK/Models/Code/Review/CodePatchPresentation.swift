import Foundation

extension CodePatch {
    /// View preferences only. Never construct a Git mutation or a comment from a display row number.
    public struct DisplayOptions: Equatable, Sendable {
        public var split = false
        public var highlightWords = true
        public var hideWhitespace = false
        public var hideImports = false

        public init() {}

        public var filtersActive: Bool { hideWhitespace || hideImports }

        public mutating func resetFilters() {
            hideWhitespace = false
            hideImports = false
        }
    }

    public struct Cell: Sendable {
        public let line: Line
        /// A range in the original text, including its original whitespace and grapheme boundaries.
        public let highlight: Range<String.Index>?
    }

    public enum DisplayRow: Identifiable, Sendable {
        case single(Cell)
        case pair(before: Cell?, after: Cell?)

        public var id: Int {
            switch self {
            case .single(let cell): cell.line.id
            case .pair(let before, let after): before?.line.id ?? after?.line.id ?? -1
            }
        }
    }
}

extension CodePatch.File {
    /// Paginate by raw lines. A partially visible hunk must never appear fully reviewed after filtering.
    public func displayRows(options: CodePatch.DisplayOptions, limit: Int) -> [CodePatch.DisplayRow] {
        let split = options.split && gutters == .both
        let end = min(lines.count, max(0, limit))
        var rows = [CodePatch.DisplayRow]()
        var index = 0
        while index < end {
            let line = lines[index]
            if line.kind == .header || line.kind == .context {
                index += 1
                if let cell = options.cell(line) {
                    if split, line.kind == .context {
                        rows.append(.pair(before: cell, after: cell))
                    } else {
                        rows.append(.single(cell))
                    }
                }
                continue
            }

            // Align only contiguous removals followed by additions. Never cross a hunk or an omission marker.
            let start = index
            while index < end && lines[index].kind == .deletion { index += 1 }
            let middle = index
            while index < end && lines[index].kind == .addition { index += 1 }

            var additions = [CodePatch.DisplayRow]()
            for offset in 0..<max(middle - start, index - middle) {
                let old = start + offset < middle ? lines[start + offset] : nil
                let new = middle + offset < index ? lines[middle + offset] : nil
                if options.hideWhitespace, let old, let new,
                    old.text.utf8IgnoringWhitespace.elementsEqual(new.text.utf8IgnoringWhitespace)
                {
                    continue
                }

                let before = old.flatMap { options.cell($0, partner: new) }
                let after = new.flatMap { options.cell($0, partner: old) }
                if split {
                    if before != nil || after != nil {
                        rows.append(.pair(before: before, after: after))
                    }
                } else {
                    if let before { rows.append(.single(before)) }
                    if let after { additions.append(.single(after)) }
                }
            }
            rows.append(contentsOf: additions)
        }
        return rows
    }
}

extension CodePatch.DisplayOptions {
    fileprivate func cell(_ line: CodePatch.Line, partner: CodePatch.Line? = nil) -> CodePatch.Cell? {
        if line.kind != .header && hideImports && line.text.isImport { return nil }
        let highlight = highlightWords ? partner.flatMap { line.text.changedWords(comparedWith: $0.text) } : nil
        return CodePatch.Cell(line: line, highlight: highlight)
    }
}

extension String {
    fileprivate var utf8IgnoringWhitespace: String.UTF8View {
        String(filter { !$0.isWhitespace }).utf8
    }

    fileprivate var isImport: Bool {
        let parts = split(maxSplits: 3, whereSeparator: \.isWhitespace)
        guard parts.count >= 2 else { return false }
        switch parts[0] {
        case "import", "#include": return true
        case "from": return parts.count == 4 && parts[2] == "import"
        case "using":
            // Keep resource-management statements such as "using var stream = …" visible.
            return parts.count == 2 && parts[1].hasSuffix(";") && !parts[1].hasPrefix("(")
        default: return false
        }
    }

    // Bound per-line tokenization on generated files. Long lines keep their original text and color.
    fileprivate func changedWords(comparedWith other: String) -> Range<String.Index>? {
        guard utf8.count <= 4096, other.utf8.count <= 4096 else { return nil }
        let a = tokens
        let b = other.tokens
        let count = min(a.count, b.count)
        var start = 0
        var suffix = 0
        while start < count && a[start].utf8.elementsEqual(b[start].utf8) { start += 1 }
        while suffix < count - start
            && a[a.count - 1 - suffix].utf8.elementsEqual(b[b.count - 1 - suffix].utf8)
        {
            suffix += 1
        }
        guard start < a.count - suffix else { return nil }
        return a[start].startIndex..<a[a.count - 1 - suffix].endIndex
    }

    private var tokens: [Substring] {
        enum Kind { case whitespace, word, punctuation }

        var result = [Substring]()
        var previous: Kind?
        var start = startIndex
        for index in indices {
            let char = self[index]
            let kind: Kind
            if char.isWhitespace {
                kind = .whitespace
            } else if char.isLetter || char.isNumber || char == "_" {
                kind = .word
            } else {
                kind = .punctuation
            }
            if previous != kind, index != start {
                result.append(self[start..<index])
                start = index
            }
            previous = kind
        }
        if start != endIndex { result.append(self[start...]) }
        return result
    }
}
