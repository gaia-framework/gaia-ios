import Foundation

/// Omitting the field keeps the previous setting on a same-model turn.
/// Automatic sends an explicit null so a prior selection can be cleared.
public enum CodeReasoning: Encodable, Sendable, Hashable {
    case automatic
    case level(String)

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .automatic: try value.encodeNil()
        case .level(let level): try value.encode(level)
        }
    }
}

extension CodeCapabilities {
    /// Model identifiers are opaque. Never infer effort support from their names or provider.
    public func reasoningLevels(for identifier: String) -> [String] {
        guard available, canCreate, !identifier.isEmpty,
              let levels = reasoningEfforts?[identifier] else { return [] }
        var seen = Set<String>()
        return levels.filter { level in
            !level.isEmpty && level.utf8.count <= 40
                && level.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }
                && seen.insert(level).inserted
        }
    }

    public func supports(_ effort: CodeReasoning, for identifier: String) -> Bool {
        switch effort {
        case .automatic: return reasoningEfforts != nil
        case .level(let value): return reasoningLevels(for: identifier).contains(value)
        }
    }
}
