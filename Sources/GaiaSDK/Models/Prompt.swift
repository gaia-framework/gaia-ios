import Foundation

public enum PromptContentPiece: Codable, Hashable, Sendable {
    case text(String)
    case inputVariable(String)

    private enum CodingKeys: String, CodingKey {
        case type
        case text
        case name
    }

    public var type: String {
        switch self {
        case .text:
            return "text"
        case .inputVariable:
            return "input_variable"
        }
    }

    public var textValue: String? {
        guard case .text(let value) = self else {
            return nil
        }

        return value
    }

    public var variableName: String? {
        guard case .inputVariable(let value) = self else {
            return nil
        }

        return value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)

        switch type {
        case "text":
            self = .text(try container.decode(String.self, forKey: .text))
        case "input_variable":
            self = .inputVariable(try container.decode(String.self, forKey: .name))
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type, in: container, debugDescription: "Unsupported prompt content piece type: \(type)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)

        switch self {
        case .text(let value):
            try container.encode(value, forKey: .text)
        case .inputVariable(let name):
            try container.encode(name, forKey: .name)
        }
    }
}

public struct Prompt: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let userId: String
    public let name: String
    public let description: String?
    public let content: [PromptContentPiece]
    public let createdAt: String
    public let updatedAt: String

    public init(
        id: String,
        userId: String,
        name: String,
        description: String?,
        content: [PromptContentPiece],
        createdAt: String,
        updatedAt: String
    ) {
        self.id = id
        self.userId = userId
        self.name = name
        self.description = description
        self.content = content
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct PromptTemplateParser: Sendable {
    private static let variablePattern = try? NSRegularExpression(pattern: #"\{\{([^{}]+)\}\}"#)
    private static let emptyVariablePattern = try? NSRegularExpression(pattern: #"\{\{\s*\}\}"#)
    private static let validVariableNamePattern = try? NSRegularExpression(pattern: #"^[a-z0-9_]+$"#)

    public static func reconstruct(_ content: [PromptContentPiece]) -> String {
        content.map { piece in
            switch piece {
            case .text(let value):
                return value
            case .inputVariable(let name):
                return "{{\(name)}}"
            }
        }
        .joined()
    }

    public static func fill(_ content: [PromptContentPiece], values: [String: String]) -> String {
        content.map { piece in
            switch piece {
            case .text(let value):
                return value
            case .inputVariable(let name):
                return values[name] ?? "{{\(name)}}"
            }
        }
        .joined()
    }

    public static func hasEmptyVariables(in template: String) -> Bool {
        let range = NSRange(template.startIndex..<template.endIndex, in: template)
        return emptyVariablePattern?.firstMatch(in: template, range: range) != nil
    }

    public static func extractVariables(from template: String) -> [String] {
        let matches = variableMatches(in: template)
        var orderedVariables: [String] = []
        var seen = Set<String>()

        for match in matches {
            let rawName = matchedVariableName(in: template, match: match).trimmingCharacters(
                in: .whitespacesAndNewlines)
            guard isValidVariableName(rawName), seen.insert(rawName).inserted else {
                continue
            }

            orderedVariables.append(rawName)
        }

        return orderedVariables
    }

    public static func parseTemplate(_ template: String) -> [PromptContentPiece] {
        let matches = variableMatches(in: template)
        var pieces: [PromptContentPiece] = []
        var lastIndex = template.startIndex

        for match in matches {
            guard let matchRange = Range(match.range, in: template) else {
                continue
            }

            let variableName = matchedVariableName(in: template, match: match).trimmingCharacters(
                in: .whitespacesAndNewlines)
            guard isValidVariableName(variableName) else {
                continue
            }

            if matchRange.lowerBound > lastIndex {
                pieces.append(.text(String(template[lastIndex..<matchRange.lowerBound])))
            }

            pieces.append(.inputVariable(variableName))
            lastIndex = matchRange.upperBound
        }

        if lastIndex < template.endIndex {
            pieces.append(.text(String(template[lastIndex...])))
        }

        if pieces.isEmpty {
            return [.text("")]
        }

        return pieces
    }

    public static func renameVariable(_ oldName: String, to newName: String, in template: String) -> String {
        let escapedName = NSRegularExpression.escapedPattern(for: oldName)
        guard let regex = try? NSRegularExpression(pattern: #"\{\{\s*"# + escapedName + #"\s*\}\}"#) else {
            return template
        }

        let range = NSRange(template.startIndex..<template.endIndex, in: template)
        return regex.stringByReplacingMatches(in: template, range: range, withTemplate: "{{\(newName)}}")
    }

    public static func isValidVariableName(_ name: String) -> Bool {
        let range = NSRange(name.startIndex..<name.endIndex, in: name)
        return !name.isEmpty && validVariableNamePattern?.firstMatch(in: name, range: range) != nil
    }

    private static func variableMatches(in template: String) -> [NSTextCheckingResult] {
        let range = NSRange(template.startIndex..<template.endIndex, in: template)
        return variablePattern?.matches(in: template, range: range) ?? []
    }

    private static func matchedVariableName(in template: String, match: NSTextCheckingResult) -> String {
        guard let range = Range(match.range(at: 1), in: template) else {
            return ""
        }

        return String(template[range])
    }
}

public struct PromptListResponse: Codable, Sendable {
    public let prompts: [Prompt]

    public init(prompts: [Prompt]) {
        self.prompts = prompts
    }
}

public struct PromptResponse: Codable, Sendable {
    public let prompt: Prompt

    public init(prompt: Prompt) {
        self.prompt = prompt
    }
}
