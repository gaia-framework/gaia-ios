import Foundation
import GaiaSDK
import Observation

typealias AgentTranscriptLoader = @MainActor (_ agent: String, _ before: String?) async throws -> CodeAgentTranscript

/// Kept by the presented detail page, never by a session or the activity list.
@MainActor @Observable
final class AgentTranscriptModel {
    enum Request: Equatable { case latest, earlier }

    private(set) var messages = [CodeAgentTranscript.Message]()
    private(set) var before: String?
    private(set) var loading: Request?
    private(set) var failed: Request?
    private(set) var unavailable = false
    private var cursors = Set<String>()

    func fetch(
        _ request: Request, agentID: String, active: Bool = false, load: AgentTranscriptLoader?
    ) async {
        guard let load, !unavailable, loading == nil, request == .latest || before != nil else { return }
        loading = request
        failed = nil
        defer { loading = nil }

        do {
            if request == .earlier {
                try await prepend(agentID: agentID, load: load)
            } else {
                let page = try await load(agentID, nil)
                try Task.checkCancellation()
                try await update(page, agentID: agentID, load: load)
            }
        } catch is CancellationError {
            return
        } catch NetworkError.httpError(404, _), NetworkError.apiError(404, _, _) {
            // Older journals can provide an assignment and result without a transcript.
            unavailable = !active && messages.isEmpty
        } catch {
            if !Task.isCancelled { failed = request }
        }
    }

    private func prepend(agentID: String, load: AgentTranscriptLoader) async throws {
        let ids = Set(messages.map(\.id))
        var consumed = Set<String>()
        var cursor = before
        while let current = cursor {
            guard consumed.insert(current).inserted else { throw NetworkError.invalidResponse }
            let page = try await load(agentID, current)
            try Task.checkCancellation()
            if let next = page.before, consumed.contains(next) || cursors.contains(next) {
                throw NetworkError.invalidResponse
            }
            // Filtering non-public events can leave an entire page empty.
            cursor = page.before
            let previous = page.messages.filter { !ids.contains($0.id) }
            if !previous.isEmpty {
                messages.insert(contentsOf: previous, at: 0)
                break
            }
        }
        cursors.formUnion(consumed)
        before = cursor
    }

    private func update(
        _ page: CodeAgentTranscript, agentID: String, load: AgentTranscriptLoader
    ) async throws {
        if !page.messages.isEmpty, messages.suffix(page.messages.count).elementsEqual(page.messages) {
            return
        }
        // A resume can span more than one page. Bridge only the gap to the
        // last displayed message and keep the user's older pages in place.
        var newestFirst = [page]
        var seen = Set<String>()
        if !messages.isEmpty {
            // Temporary streaming IDs are replaced when a reply is saved.
            // Any shared event anchors the page, even if the last ID changed.
            let existing = Set(messages.map(\.id))
            while let oldest = newestFirst.last, !oldest.messages.contains(where: { existing.contains($0.id) }),
                  let cursor = oldest.before {
                guard seen.insert(cursor).inserted else { throw NetworkError.invalidResponse }
                newestFirst.append(try await load(agentID, cursor))
                try Task.checkCancellation()
            }
        }

        var ids = Set<String>()
        let updates = newestFirst.reversed().flatMap(\.messages).filter { ids.insert($0.id).inserted }
        if let first = updates.first, let overlap = messages.lastIndex(where: { $0.id == first.id }) {
            if !messages[overlap...].elementsEqual(updates) {
                messages.replaceSubrange(overlap..., with: updates)
            }
        } else {
            messages = updates
            before = newestFirst.last?.before
            cursors = seen
        }
    }
}
