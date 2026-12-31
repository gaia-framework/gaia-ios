import Foundation

/// One complete Git diff3 conflict in an editable draft. Choosing a side edits only that block.
/// This type never writes to the repository or changes the required save approval.
public struct CodeMergeConflict: Sendable, Identifiable {
    public enum Side: Sendable { case current, incoming }

    public let id = UUID()
    public let line: Int
    public let current: String
    public let base: String
    public let incoming: String

    private let draft: String
    private let bounds: Range<String.Index>

    /// Allow manual editing when markers are incomplete, nested or ambiguous.
    public init?(in draft: String) {
        guard draft.utf8.count <= 256 * 1024 else { return nil }
        let markers = ["<<<<<<< Current", "||||||| Base", "=======", ">>>>>>> Incoming"]
        var matches = [Range<String.Index>]()
        var cursor = draft.startIndex
        var number = 0
        var startLine = 0
        while cursor < draft.endIndex {
            number += 1
            let end = draft[cursor...].firstIndex { $0 == "\n" || $0 == "\r\n" } ?? draft.endIndex
            let row = draft[cursor..<end]
            let next = end == draft.endIndex ? end : draft.index(after: end)
            if let marker = markers.firstIndex(where: { row == $0 }) {
                // A standalone underline is ordinary Markdown outside a conflict.
                if marker == 2 && matches.isEmpty {
                    cursor = next
                    continue
                }
                guard marker == matches.count else { return nil }
                if marker == 0 { startLine = number }
                matches.append(cursor..<next)
                if matches.count == markers.count { break }
            }
            cursor = next
        }
        guard matches.count == markers.count else { return nil }
        self.draft = draft
        line = startLine
        bounds = matches[0].lowerBound..<matches[3].upperBound
        current = String(draft[matches[0].upperBound..<matches[1].lowerBound])
        base = String(draft[matches[1].upperBound..<matches[2].lowerBound])
        incoming = String(draft[matches[2].upperBound..<matches[3].lowerBound])
    }

    /// An editor may have received another change while the comparison sheet was open.
    public func resolving(_ side: Side, in latest: String) -> String? {
        guard draft.utf8.elementsEqual(latest.utf8) else { return nil }
        var result = draft
        result.replaceSubrange(bounds, with: side == .current ? current : incoming)
        return result
    }
}
