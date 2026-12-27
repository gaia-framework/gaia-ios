import Foundation

/// The lead owns all repository actions regardless of how analyses are distributed.
public enum CodeDelegation: String, Encodable, CaseIterable, Sendable {
    case standard, team
}

extension CodeCapabilities {
    public var supportedDelegation: [CodeDelegation] {
        guard available, canCreate, let delegationModes else { return [] }
        return CodeDelegation.allCases.filter { delegationModes.contains($0.rawValue) }
    }
}

extension CodeSession.Activity {
    public struct Agent: Identifiable, Decodable, Sendable {
        public let id: String
        public let name: String
        public let task: String
        public let model: String
        public let status: String
        public let updatedAt: String
        public let summary: String?
        public let team: String?
        public let context: Context?

        public var active: Bool { status == "queued" || status == "running" }
        public var timestamp: Date? { CodeSession.Activity.date(updatedAt) }
    }
}
