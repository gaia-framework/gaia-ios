import Foundation

/// Owned by one socket on the main queue. No utterance, tool input or approval
/// is retained. A silent tool response has no buffers to wait for. Once audio
/// has been scheduled, only device completion can release that continuation.
struct RealtimePlayback {
    struct Receipt: Equatable {
        let id: String
        let completed: Bool
    }

    private var response: String?
    private var retired: Set<String> = []
    private var interruptedEntries: Set<String> = []
    private var notifiedEntries: Set<String> = []
    private var currentEntry: String?
    private var clearedEntry: String?
    private var entryIndex: Int?
    private var tickets: Set<UUID> = []
    private var interrupted = false
    private var pending: [String: (cancel: Bool, response: String?)] = [:]
    private var seen: Set<String> = []

    mutating func observeEntry(_ metadata: RealtimeTimelineMetadata, assistant: Bool) -> Bool {
        guard let id = metadata.entryId ?? metadata.timelineItemId, !interruptedEntries.contains(id) else { return false }
        if assistant {
            if let index = metadata.entryIndex, let latest = entryIndex, index < latest { return false }
            currentEntry = id
            entryIndex = metadata.entryIndex ?? entryIndex
        }
        return true
    }

    func accepts(_ metadata: RealtimeTimelineMetadata) -> Bool {
        guard let id = metadata.entryId ?? metadata.timelineItemId else { return false }
        return !interruptedEntries.contains(id)
    }

    mutating func interruptEntry(_ metadata: RealtimeTimelineMetadata) -> Bool? {
        guard let id = metadata.entryId ?? metadata.timelineItemId, notifiedEntries.insert(id).inserted else { return nil }
        interruptedEntries.insert(id)
        // The next response can start before its entry arrives. Deliver the
        // transcript interruption once, without clearing the new audio.
        if let currentEntry { return id == currentEntry && id != clearedEntry }
        // An interrupted response can end before its first transcript fragment.
        // An unbound entry cannot identify a replacement provider response.
        return response == nil || retired.isEmpty
    }

    func accepts(responseId id: String?) -> Bool {
        guard let id else { return true }
        return !retired.contains(id)
    }

    /// A new provider response can be tool-only, with no audio delta at all.
    /// Never let an old response.done event re-arm a cancelled response.
    mutating func observeResponse(_ id: String?) {
        guard let id, id != response, accepts(responseId: id) else { return }
        if let response {
            retired.insert(response)
            // A new response can supersede the previous one without a speech event.
            // After an explicit interrupt, the next entry may already have arrived.
            if !interrupted, let currentEntry {
                clearedEntry = currentEntry
                self.currentEntry = nil
            }
        }
        response = id
        interrupted = false
    }

    mutating func shouldClearFailedResponse(_ id: String?) -> Bool {
        guard let id else { return true }
        guard retired.insert(id).inserted else { return false }
        return response == nil || id == response
    }

    /// Provider response identifiers are optional. Never reinterpret an untagged
    /// stream as proof of the user's position within a sentence.
    mutating func schedule(responseId id: String?) -> UUID? {
        guard accepts(responseId: id) else { return nil }
        observeResponse(id)
        interrupted = false
        let ticket = UUID()
        tickets.insert(ticket)
        return ticket
    }

    mutating func finish(_ ticket: UUID) -> [Receipt] {
        guard tickets.remove(ticket) != nil else { return [] }
        return drain()
    }

    mutating func wait(_ id: String, responseId: String?, supportsCancellation: Bool) -> [Receipt] {
        guard seen.insert(id).inserted else { return [] }
        guard !interrupted, accepts(responseId: responseId),
              responseId == nil || response == nil || responseId == response else {
            return supportsCancellation ? [Receipt(id: id, completed: false)] : []
        }
        pending[id] = (supportsCancellation, responseId ?? response)
        return drain()
    }

    func waiting(_ id: String) -> Bool { pending[id] != nil }

    mutating func timeout(_ id: String) -> [Receipt] {
        guard let supported = pending.removeValue(forKey: id), supported.cancel else { return [] }
        return [Receipt(id: id, completed: false)]
    }

    mutating func interrupt(responseId: String? = nil) -> [Receipt] {
        if let id = responseId ?? response { retired.insert(id) }
        clearedEntry = currentEntry
        if let currentEntry, !tickets.isEmpty || !pending.isEmpty { interruptedEntries.insert(currentEntry) }
        tickets.removeAll()
        interrupted = true
        retired.formUnion(pending.values.compactMap(\.response))
        let receipts = pending.compactMap { $0.value.cancel ? Receipt(id: $0.key, completed: false) : nil }
        pending.removeAll()
        return receipts
    }

    private mutating func drain() -> [Receipt] {
        guard tickets.isEmpty, !interrupted, !pending.isEmpty else { return [] }
        let receipts = pending.compactMap { id, wait -> Receipt? in
            let current = wait.response == nil || response == nil || wait.response == response
            return current || wait.cancel ? Receipt(id: id, completed: current) : nil
        }
        pending.removeAll()
        return receipts
    }
}
