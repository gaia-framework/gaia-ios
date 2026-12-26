import Foundation

/// A handle to a range displayed by the current scoped comparison. No source
/// text, action names or command options are accepted from the user.
public struct CodeHunk: Equatable, Sendable {
    public let path: String
    public let range: String
    public let scope: CodeDiffScope
    public let lastLineIndex: Int
    let selector: String
    let sessionID: String
    let version: Int
    let revision: String

    static func eligible(_ session: CodeSession, _ scope: CodeDiffScope, _ catalog: CodeCapabilities) -> Bool {
        catalog.canReview && catalog.allowsEditing(session) && catalog.reviewScopes == true &&
            (scope == .unstaged || scope == .staged) && catalog.actions?.contains("stageHunk") == true &&
            catalog.actions?.contains("unstageHunk") == true
    }
}

public extension CodePatch {
    /// Keyed by header line ID. Ambiguous paths, ranges and partial reviews only
    /// support whole-file operations. The backend regenerates and checks the diff.
    func stageableHunks(scope: CodeDiffScope, in session: CodeSession,
                        capabilities: CodeCapabilities) -> [Int: CodeHunk] {
        guard CodeHunk.eligible(session, scope, capabilities),
              let revision = session.review?.revision, !revision.isEmpty,
              !comparison.truncated, let base = comparison.base,
              [base, comparison.revision].allSatisfy({ !$0.isEmpty && $0.utf8.count < 180 &&
                  $0.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                      (97...122).contains($0) || $0 == 45 || $0 == 95 }) }),
              let paths = comparison.files, paths.count == files.count,
              CodePathNode.hasUniquePaths(paths.map(\.path)) else { return [:] }
        let rows = comparison.diff.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let starts = rows.indices.filter { rows[$0].hasPrefix("diff --git ") }
        guard starts.first == 0, starts.count == files.count else { return [:] }
        var result = [Int: CodeHunk]()
        for (index, file) in files.enumerated() {
            guard file.verifiedPath, file.status == "M", file.previous == nil,
                  paths[index].path.utf8.elementsEqual(file.path.utf8) else { continue }
            let end = index + 1 < starts.count ? starts[index + 1] : rows.count
            let block = rows[starts[index]..<end]
            let metadata = block.prefix { !$0.hasPrefix("@@ ") }
            // Leave Git-quoted or ambiguous paths to file staging. A name
            // inferred from only one side of a split header is insufficient.
            guard metadata.first?.utf8.elementsEqual("diff --git a/\(file.path) b/\(file.path)".utf8) == true,
                  metadata.contains(where: { $0.utf8.elementsEqual("--- a/\(file.path)".utf8) }),
                  metadata.contains(where: { $0.utf8.elementsEqual("+++ b/\(file.path)".utf8) }),
                  !metadata.contains(where: { row in
                      ["old mode ", "new mode ", "rename ", "Binary "].contains { row.hasPrefix($0) }
                  }), !block.contains(where: { $0.contains("\u{fffd}") }) else { continue }
            let headers = file.lines.indices.filter { file.lines[$0].kind == .header && file.lines[$0].text.hasPrefix("@@ ") }
            var seen = Set<String>()
            var selections = [Int: CodeHunk]()
            for (number, offset) in headers.enumerated() {
                let line = file.lines[offset]
                let last = (number + 1 < headers.count ? headers[number + 1] : file.lines.count) - 1
                guard last > offset, block.indices.contains(line.id),
                      let range = Self.validRange(line.text, lines: file.lines[(offset + 1)...last]),
                      seen.insert(range).inserted else { break }
                let selector = "\(base):\(comparison.revision):\(range)"
                guard selector.utf8.count <= 200 else { break }
                selections[line.id] = CodeHunk(path: file.path, range: range, scope: scope, lastLineIndex: last,
                                                selector: selector, sessionID: session.id, version: session.version,
                                                revision: revision)
            }
            if selections.count == headers.count { result.merge(selections) { existing, _ in existing } }
        }
        return result
    }

    private static func validRange(_ text: String, lines: ArraySlice<Line>) -> String? {
        guard let span = text.range(of: #"^@@ -[0-9]+(?:,[0-9]+)? \+[0-9]+(?:,[0-9]+)? @@"#, options: .regularExpression),
              lines.contains(where: { $0.kind == .addition || $0.kind == .deletion }),
              lines.allSatisfy({ $0.kind != .header || $0.text.hasPrefix("\\ ") }) else { return nil }
        let header = text[span]
        let fields = header.split(separator: " ")
        func count(_ field: Substring) -> Int? {
            let parts = field.split(separator: ",")
            return parts.count == 1 ? 1 : Int(parts[1])
        }
        guard count(fields[1]) == lines.filter({ $0.before != nil }).count,
              count(fields[2]) == lines.filter({ $0.after != nil }).count else { return nil }
        return String(header)
    }
}
