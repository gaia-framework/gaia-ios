import Foundation

/// A single GAIA server-sent event. Unknown event names and JSON payloads are preserved.
public struct RunEvent: Sendable {
    public let event: String?
    public let sequence: Int?
    public let data: JSONValue?

    public init(frame: String) {
        let rawEvent = frame.replacingOccurrences(of: "\r\n", with: "\n")
        var eventName: String?
        var sequence: Int?
        var dataLines: [String] = []

        rawEvent.split(separator: "\n", omittingEmptySubsequences: false).forEach { rawLine in
            let line = String(rawLine)
            if line.hasPrefix("event:") {
                eventName = line.dropFirst("event:".count).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("id:") {
                let rawId = line.dropFirst("id:".count).trimmingCharacters(in: .whitespaces)
                sequence = Int(rawId)
            } else if line.hasPrefix("data:") {
                dataLines.append(line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces))
            }
        }

        let data: JSONValue?
        if dataLines.isEmpty {
            data = nil
        } else {
            let combined = dataLines.joined(separator: "\n")
            data = combined.data(using: .utf8).flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
        }

        self.event = eventName
        self.sequence = sequence
        self.data = data
    }
}
