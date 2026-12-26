import GaiaSDK

/// Local edits shadow provisional voice answers for that item only. A refresh
/// may fill another item without replacing a draft or moving a focused editor.
struct QuestionGroupDraft: Codable, Equatable {
    typealias Item = CodeSession.Question.Item

    struct Entry: Codable, Equatable {
        var draft = ""
        var suggestion: String?
        var skipped = false

        var text: String { suggestion ?? draft }

        var reply: CodeSession.Question.Reply? {
            if skipped { return .skip }
            return CodeSession.Question.accepts(text) ? .answer(text) : nil
        }
    }

    private(set) var position = 0
    private var edits: [String: Entry] = [:]
    var reviewing = false

    func matches(_ items: [Item]) -> Bool {
        items.indices.contains(position) && edits.keys.allSatisfy { id in items.contains { $0.id == id } }
    }

    func current(in items: [Item]) -> Item? {
        items.indices.contains(position) ? items[position] : items.first
    }

    mutating func select(_ index: Int, in items: [Item]) {
        guard items.indices.contains(index) else { return }
        reviewing = false
        position = index
    }

    subscript(item: Item) -> Entry {
        get { edits[item.id] ?? Entry(draft: item.draft ?? "", skipped: item.skipped == true) }
        set { edits[item.id] = newValue }
    }

    func hasLocalEdit(_ item: Item) -> Bool { edits[item.id] != nil }

    mutating func useVoice(_ item: Item) { edits.removeValue(forKey: item.id) }

    func completed(in items: [Item]) -> Int {
        items.filter { self[$0].reply != nil }.count
    }

    func submission(for items: [Item]) -> [String: CodeSession.Question.Reply]? {
        guard (2...5).contains(items.count) else { return nil }
        var answers: [String: CodeSession.Question.Reply] = [:]
        for item in items {
            guard answers[item.id] == nil, let reply = self[item].reply else { return nil }
            answers[item.id] = reply
        }
        return answers
    }
}
