import Foundation
import GaiaSDK
import Combine

extension InteractiveAnswer.Node {
    // The API identifies an option by position. Keep equal-valued options
    // distinct in the picker while formulas continue to see the actual value.
    private var needsChoiceIndices: Bool { Set(items.map(\.value)).count != items.count }

    func choice(at index: Int) -> String {
        needsChoiceIndices ? String(index) : items[index].value
    }

    var initialChoice: String {
        guard kind == .options || kind == .select, !items.isEmpty else { return initialValue }
        return choice(at: items.firstIndex(where: { $0.value == value }) ?? 0)
    }

    private func storedIndex(_ stored: String) -> Int? {
        guard let index = Int(stored), String(index) == stored, items.indices.contains(index) else { return nil }
        return index
    }

    private func choiceIndex(_ selection: String) -> Int? {
        needsChoiceIndices ? storedIndex(selection) : items.firstIndex { $0.value == selection }
    }

    func choiceValue(_ selection: String?) -> String {
        guard let selection else { return initialValue }
        guard kind == .options || kind == .select else { return selection }
        return choiceIndex(selection).map { items[$0].value } ?? initialValue
    }

    func decodeChoice(_ stored: String) -> String? {
        switch kind {
        case .checkbox: return ["true", "false"].contains(stored) ? stored : nil
        case .slider:
            guard let config = InteractiveAnswer.SliderConfig(value),
                  let number = Double(stored), number.isFinite, number >= config.minimum, number <= config.maximum,
                  InteractiveAnswer.number(number) == stored else { return nil }
            let ticks = (number - config.minimum) / config.step
            return abs(ticks - ticks.rounded()) <= 1e-7 ? stored : nil
        case .options, .select:
            return storedIndex(stored).map { choice(at: $0) }
        case .checklist:
            return stored.utf8.count == items.count && stored.allSatisfy { $0 == "0" || $0 == "1" } ? stored : nil
        default: return nil
        }
    }

    func encodeChoice(_ selection: String) -> String? {
        if kind == .options || kind == .select { return choiceIndex(selection).map { String($0) } }
        return decodeChoice(selection)
    }

    func carry(_ selection: String, from earlier: Self) -> String? {
        guard earlier.id == id, earlier.kind == kind, earlier.encodeChoice(selection) != nil else { return nil }
        func unique(_ label: String, in node: Self) -> Int? {
            let indices = node.items.indices.filter { node.items[$0].label == label }
            return indices.count == 1 ? indices.first : nil
        }
        switch kind {
        case .checklist:
            let bits = Array(selection)
            let checked = items.map { item in
                guard unique(item.label, in: self) != nil, let old = unique(item.label, in: earlier) else { return "0" }
                return bits[old] == "1" ? "1" : "0"
            }.joined()
            return checked.contains("1") ? checked : nil
        case .options, .select:
            guard let old = earlier.choiceIndex(selection) else { return nil }
            let label = earlier.items[old].label
            guard unique(label, in: earlier) != nil, let index = unique(label, in: self) else { return nil }
            return choice(at: index)
        case .slider where value == earlier.value:
            // A model may reword the label without changing the ID, default, bounds or step.
            return decodeChoice(selection)
        default:
            return label == earlier.label && initialValue == earlier.initialValue ? decodeChoice(selection) : nil
        }
    }
}

@MainActor
final class AnswerChoices: ObservableObject {
    enum Status: String {
        case local = ""
        case loading = "Loading choices…"
        case saving = "Saving choices…"
        case ready = "Choices save automatically"
        case saved = "Choices saved"
        case failed = "Couldn’t sync choices"
        case conflict = "Choices changed on another device"
    }

    struct Target: Equatable {
        let conversation: String
        let parts: [AnswerPart]
        let earlier: [AnswerPart]
        let authority: UUID
        let profile: ServerProfile?
        var current: Bool {
            authority == OAuthCredentialState.shared.currentAuthority && profile == ServerProfile.current
        }
    }

    @Published private(set) var inputs = [String: String]()
    @Published private(set) var status = Status.local
    private var remote = [String: InteractiveAnswerState]()
    private var client: ConversationsClient?
    private var target: Target?
    private var pending: Task<Void, Never>?
    private var generation = UUID()
    private var writing = false
    // Only unacknowledged edits may take precedence over a newer snapshot.
    private var edited = Set<String>()

    func connect(_ target: Target?, client: ConversationsClient?) async {
        guard let target, target.current, !target.conversation.isEmpty, let client else { return }
        if let existing = self.target {
            let sameCard = existing.authority == target.authority && existing.profile == target.profile
                && existing.conversation == target.conversation
                && existing.parts.first?.invocation == target.parts.first?.invocation
                && (existing.parts.first?.message == nil || existing.parts.first?.message == target.parts.first?.message)
            if !sameCard {
                inputs = [:]
                edited = []
            } else if status == .conflict || (existing.parts == target.parts && (status == .saving || status == .failed)) {
                // Revealing older history can change the predecessor of a visible card.
                // Keep its conflict until the user explicitly chooses Load latest.
                self.target = target
                self.client = client
                return
            }
        }
        self.target = target
        self.client = client
        await load()
    }

    private func load() async {
        guard let target, let client else { return }
        let id = UUID()
        generation = id
        remote = [:]
        pending?.cancel()
        let parts = target.parts.filter { !$0.controls.isEmpty && $0.message != nil }
        guard !parts.isEmpty else { status = .local; return }
        status = .loading
        func read(_ part: AnswerPart) async throws -> InteractiveAnswerState {
            guard let message = part.message, id == generation, target.current else { throw CancellationError() }
            let state = try await client.getInteractiveState(conversation: target.conversation,
                                                             message: message, invocation: part.invocation)
            guard state.revision >= 0, state.values.allSatisfy({ key, value in
                part.controls.first(where: { $0.id == key })?.decodeChoice(value) != nil
            }) else { throw NetworkError.invalidResponse }
            return state
        }
        do {
            var current = [String: InteractiveAnswerState]()
            var restored = [String: String]()
            for part in parts {
                let state = try await read(part)
                current[part.invocation] = state
                for node in part.controls {
                    restored[node.id] = state.values[node.id].flatMap(node.decodeChoice)
                }
            }
            let fresh = parts.filter { current[$0.invocation]?.revision == 0 }.flatMap(\.controls)
            for part in target.earlier where part.message != nil && !part.controls.isEmpty && !fresh.isEmpty {
                let old = try await read(part)
                for previous in part.controls {
                    guard let next = fresh.first(where: { $0.id == previous.id }),
                          let value = old.values[previous.id].flatMap(previous.decodeChoice) else { continue }
                    restored[next.id] = next.carry(value, from: previous)
                }
            }
            guard id == generation, target.current, !Task.isCancelled else { return }
            remote = current
            var next = inputs
            for control in parts.flatMap(\.controls) where !edited.contains(control.id) {
                next[control.id] = restored[control.id]
            }
            inputs = next
            status = .ready
            await flush()
        } catch {
            if id == generation && target.current && !Task.isCancelled { status = .failed }
        }
    }

    func change(_ key: String, _ value: String) {
        inputs[key] = value.answerPrefix(180)
        // A local-only field must never become a pending edit if refreshed
        // content later reuses its ID for a saved control.
        guard target?.parts.contains(where: { $0.controls.contains { $0.id == key } }) == true else { return }
        edited.insert(key)
        schedule()
    }

    func reset() {
        for node in target?.parts.flatMap(\.controls) ?? [] {
            inputs[node.id] = nil
            edited.insert(node.id)
        }
        schedule()
    }

    func retry() async {
        if status == .failed && !remote.isEmpty {
            status = .saving
            await flush()
        } else {
            if status == .conflict { edited.removeAll() }
            await load()
        }
    }

    private func schedule() {
        guard !remote.isEmpty, status != .failed, status != .conflict else { return }
        status = .saving
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            pending = nil
            await flush()
        }
    }

    private func selections(for part: AnswerPart) -> [String: String] {
        var result = [String: String]()
        for node in part.controls { result[node.id] = inputs[node.id].flatMap(node.encodeChoice) }
        return result
    }

    func flush() async {
        guard let target, target.current, let client, !writing, !remote.isEmpty,
              status != .conflict, status != .failed else { return }
        let id = generation
        writing = true
        defer {
            writing = false
            if id != generation && status == .ready { schedule() }
        }
        do {
            // The next edit always uses the last *acknowledged* revision. A write
            // response must never replace newer, still-local edits.
            while id == generation, target.current {
                var changed = false
                for part in target.parts {
                    guard let message = part.message, let prior = remote[part.invocation] else { continue }
                    let values = selections(for: part)
                    guard values != prior.values else { continue }
                    status = .saving
                    let state = try await client.putInteractiveState(conversation: target.conversation, message: message,
                        invocation: part.invocation, state: .init(revision: prior.revision, values: values))
                    guard id == generation, target.current else { return }
                    guard state.revision > prior.revision, state.values == values else { throw NetworkError.invalidResponse }
                    remote[part.invocation] = state
                    changed = true
                }
                if !changed { break }
            }
            if id == generation && target.current {
                for part in target.parts where remote[part.invocation] != nil {
                    edited.subtract(part.controls.map(\.id))
                }
                status = remote.values.contains { $0.revision > 0 } ? .saved : .ready
            }
        } catch {
            guard id == generation, target.current else { return }
            switch error {
            case NetworkError.apiError(409, _, _), NetworkError.httpError(409, _): status = .conflict
            default: status = .failed
            }
        }
    }
}
