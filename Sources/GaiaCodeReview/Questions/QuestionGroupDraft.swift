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

    /// Optional for drafts written before we tracked the editor’s position.
    private var openedEditor: Bool?

    func matches(_ items: [Item]) -> Bool {
        items.indices.contains(position) && edits.keys.allSatisfy { id in items.contains { $0.id == id } }
    }

    func current(in items: [Item]) -> Item? {
        items.indices.contains(position) ? items[position] : items.first
    }

    /// Follow spoken answers until a person opens the sheet. Then respect
    /// their place in the form, even when the selected item has a voice draft.
    func preview(in items: [Item]) -> Self {
        guard openedEditor != true, edits.isEmpty, position == 0, !reviewing,
              let selected = current(in: items), self[selected].reply != nil else { return self }
        var result = self
        if let next = items.firstIndex(where: { self[$0].reply == nil }) {
            result.select(next, in: items)
        } else {
            result.reviewing = true
        }
        return result
    }

    mutating func open(in items: [Item]) {
        self = preview(in: items)
        openedEditor = true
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

    /// Compare the two effective replies. Picking a suggestion identical to
    /// the spoken answer, or skipping twice, is not a conflict.
    func differsFromVoice(_ item: Item) -> Bool {
        guard let edit = edits[item.id], let reply = edit.reply else { return false }
        if item.skipped == true { return !edit.skipped }
        guard let voice = item.draft, CodeSession.Question.accepts(voice) else { return false }
        switch reply {
        case .skip:
            return true
        case .answer(let text):
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
                != voice.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Show short alternatives inline. A long spoken reply is still available
    /// in the editor, without overshadowing the text being submitted.
    func voiceDifference(_ item: Item) -> String? {
        guard differsFromVoice(item) else { return nil }
        if item.skipped == true { return "Skipped by voice" }

        guard let draft = item.draft?.trimmingCharacters(in: .whitespacesAndNewlines),
              draft.count <= 80, !draft.contains(where: \.isNewline) else {
            return "Voice draft differs"
        }

        return "Voice draft differs · “\(draft)”"
    }

    mutating func useVoice(_ item: Item) {
        edits.removeValue(forKey: item.id)
    }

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
