import Foundation

/// Parses unified diffs without interpreting any repository text as markup.
/// Line numbers restart at each hunk. Headers and omission markers have no source location.
public struct CodePatch: Sendable {
    public enum Gutters: Sendable { case old, new, both }

    public struct File: Identifiable, Sendable {
        public let id: Int
        public let path: String

        /// The repository path for copying, never a display fallback or untrusted diff header.
        /// A truncated review can supply a path without enough data to stage or comment.
        public let repositoryPath: String?
        public let previous: String?
        public let status: String
        public let lines: [Line]
        public let additions: Int
        public let removals: Int
        public let verifiedPath: Bool
        public let gutters: Gutters

        /// Reserve a single aligned line-number column, even across distant hunks.
        public let numberDigits: Int

        fileprivate static func digits(in lines: [Line]) -> Int {
            let largest = lines.reduce(0) { max($0, $1.before ?? 0, $1.after ?? 0) }
            return String(largest).count
        }
    }

    public struct Line: Identifiable, Sendable {
        public enum Kind: Sendable { case addition, deletion, context, header }
        public let id: Int
        public let kind: Kind
        public let before: Int?
        public let after: Int?
        public let text: String

        /// Presentation only. Comments, staging and split views retain both coordinates.
        public var unifiedNumber: Int? {
            kind == .deletion ? before : after ?? before
        }
    }

    public let files: [File]
    let comparison: CodeSession.Review

    public func matching(_ query: String) -> [File] {
        guard !query.isEmpty else { return files }
        return files.filter { $0.path.localizedStandardContains(query) ||
            $0.previous?.localizedStandardContains(query) == true }
    }

    public init(_ review: CodeSession.Review) {
        comparison = review
        // Keep the first matching entry in metadata order, even on renames
        // where both the old header and new path identify a changed file.
        let metadata = review.files ?? []
        // Staging and line comments use the resolved path. Canonically equivalent
        // spellings may be two different files in the same Git checkout.
        var byPath = [Data: Int]()
        var byHeader = [Data: Int]()
        for index in metadata.indices.reversed() {
            let file = metadata[index]
            byPath[Data(file.path.utf8)] = index
            let header = "diff --git a/\(file.previous ?? file.path) b/\(file.path)"
            byHeader[Data(header.utf8)] = index
        }
        var files = [File]()
        var lines = [Line]()
        var header = ""
        var old: String?
        var new: String?
        var hunk: Hunk?
        var noOldFile = false
        var noNewFile = false
        func finish() {
            guard !header.isEmpty || !lines.isEmpty else { return }
            let name = (new ?? old).flatMap { byPath[Data($0.utf8)] }
            let index = min(name ?? metadata.count, byHeader[Data(header.utf8)] ?? metadata.count)
            let supplied = index < metadata.count ? metadata[index] : nil
            let path = supplied?.path ?? new ?? old ?? header
            let status = supplied?.status.lowercased() ?? ""
            let addition = noOldFile || ["a", "added", "new"].contains(status)
            let deletion = noNewFile || ["d", "deleted", "removed"].contains(status)
            // Decide once per file. Never hide a number from any mixed or context hunk,
            // even if metadata in an imported snapshot disagrees with the patch.
            let gutters: Gutters
            if addition && !deletion && lines.allSatisfy({ $0.before == nil }) { gutters = .new }
            else if deletion && !addition && lines.allSatisfy({ $0.after == nil }) { gutters = .old }
            else { gutters = .both }
            files.append(File(id: files.count, path: path.isEmpty ? "Changes" : path,
                repositoryPath: supplied?.path,
                previous: supplied?.previous, status: supplied?.status ?? "", lines: lines,
                additions: lines.filter { $0.kind == .addition }.count,
                removals: lines.filter { $0.kind == .deletion }.count, verifiedPath: supplied != nil,
                gutters: gutters, numberDigits: File.digits(in: lines)))
            lines = []
            old = nil
            new = nil
            hunk = nil
            noOldFile = false
            noNewFile = false
        }
        var parts = review.diff.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if parts.last == "" { parts.removeLast() }
        for (id, row) in parts.enumerated() {
            if row.hasPrefix("diff --git ") {
                finish()
                header = row
                continue
            }
            if row.hasPrefix("@@ ") { hunk = Hunk(header: row) }
            else if let line = hunk?.consume(row, id: id) { lines.append(line); continue }
            else if row.hasPrefix("--- a/") { old = String(row.dropFirst(6)); continue }
            else if row.hasPrefix("+++ b/") { new = String(row.dropFirst(6)); continue }
            else if row == "--- /dev/null" { noOldFile = true; continue }
            else if row == "+++ /dev/null" { noNewFile = true; continue }
            else if row.hasPrefix("index ") { continue }
            lines.append(Line(id: id, kind: .header, before: nil, after: nil, text: row))
        }
        finish()
        // A snapshot can keep its changed paths even when the patch body is omitted.
        // Show the paths without inventing line numbers or offering staging on unseen edits.
        if files.isEmpty || review.truncated {
            var listed = Set(files.map { Data($0.path.utf8) })
            for entry in review.files ?? [] where !entry.path.isEmpty && listed.insert(Data(entry.path.utf8)).inserted {
                files.append(File(id: files.count, path: entry.path, repositoryPath: entry.path,
                    previous: entry.previous,
                    status: entry.status, lines: [], additions: 0, removals: 0,
                    verifiedPath: false, gutters: .both, numberDigits: 1))
            }
        }
        self.files = files
    }

    private struct Hunk {
        private var old: Range<Int>
        private var new: Range<Int>

        init?(header: String) {
            let parts = header.split(separator: " ", maxSplits: 4)
            guard parts.count >= 4, parts[3] == "@@",
                  let old = Self.range(parts[1], "-"), let new = Self.range(parts[2], "+") else { return nil }
            self.old = old
            self.new = new
        }

        private static func range(_ part: Substring, _ sign: Character) -> Range<Int>? {
            guard part.first == sign else { return nil }
            let numbers = part.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
            guard (1...2).contains(numbers.count), let start = Int(numbers[0]), start >= 0,
                  let count = numbers.count == 2 ? Int(numbers[1]) : 1, count >= 0,
                  start > 0 || count == 0, start <= Int.max - count else { return nil }
            return start..<(start + count)
        }

        mutating func consume(_ row: String, id: Int) -> Line? {
            let kind: Line.Kind
            switch row.first {
            case "-" where !old.isEmpty: kind = .deletion
            case "+" where !new.isEmpty: kind = .addition
            case " " where !old.isEmpty && !new.isEmpty: kind = .context
            default: return nil
            }
            let before = kind == .addition ? nil : old.lowerBound
            let after = kind == .deletion ? nil : new.lowerBound
            if before != nil { old = old.dropFirst() }
            if after != nil { new = new.dropFirst() }
            return Line(id: id, kind: kind, before: before, after: after, text: String(row.dropFirst()))
        }
    }
}

public struct CodePathNode: Identifiable, Sendable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let children: [CodePathNode]?

    // Repository path identity is the exact sequence of UTF-8 bytes. String
    // equality would conflate composed and decomposed filenames.
    static func hasUniquePaths(_ paths: [String]) -> Bool {
        var seen = Set<Data>()
        return paths.allSatisfy { seen.insert(Data($0.utf8)).inserted }
    }

    public static func tree(paths: [String]) -> [Self] {
        let valid = paths.compactMap { path -> [Data]? in
            // Split on the literal slash, including before a combining mark.
            let parts = path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
            guard (1...128).contains(parts.count), parts.allSatisfy({
                !$0.isEmpty && !$0.elementsEqual(".".utf8) && !$0.elementsEqual("..".utf8)
            }) else { return nil }
            return parts.map { Data($0) }
        }
        func build(_ entries: [[Data]], depth: Int, prefix: String) -> [Self] {
            let groups = Dictionary(grouping: entries) { $0[depth] }
            return groups.map { component, entries in
                let name = String(decoding: component, as: UTF8.self)
                let full = prefix + name
                let children = entries.filter { $0.count > depth + 1 }
                return Self(path: full, name: name,
                            children: children.isEmpty ? nil : build(children, depth: depth + 1, prefix: full + "/"))
            }.sorted { lhs, rhs in
                if (lhs.children == nil) != (rhs.children == nil) { return lhs.children != nil }
                let order = lhs.name.localizedStandardCompare(rhs.name)
                if order == .orderedSame { return lhs.name.utf8.lexicographicallyPrecedes(rhs.name.utf8) }
                return order == .orderedAscending
            }
        }
        return build(valid, depth: 0, prefix: "")
    }
}
