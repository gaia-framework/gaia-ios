import Foundation

/// Display names only. Selection and submission always use the provider's exact ID.
public enum CodeModelName {
    /// Preserve exact IDs when a provider prefix or alias distinguishes two options.
    public static func menuTitle(_ value: String, choices: [String]) -> String {
        let title = shortName(value)
        return choices.contains { $0 != value && shortName($0) == title } ? value : title
    }

    public static func shortName(_ value: String) -> String {
        let name = value.split(separator: "/").last.map(String.init) ?? value
        guard !name.isEmpty else { return "Default" }
        let parts = name.split(separator: "-")
        guard let family = parts.first, ["gpt", "claude", "gemini"].contains(family),
              parts.count > 1 else { return name }
        if family == "gpt" {
            return (["GPT-" + parts[1]] + parts.dropFirst(2).map { $0.capitalized }).joined(separator: " ")
        }
        return parts.map { $0.capitalized }.joined(separator: " ")
    }
}

/// One index per composer or picker. Reuse it during typing and filtering,
/// and invalidate it when the set of provider IDs changes.
@MainActor
public final class CodeModelTitles {
    private var ids: [String] = []
    private var cached: [String: String] = [:]

    public init() {}

    public func titles(for models: [String]) -> [String: String] {
        guard ids != models else { return cached }
        var titles: [String: String] = [:]
        var firstByTitle: [String: String] = [:]
        for model in models {
            let title = CodeModelName.shortName(model)
            if let first = firstByTitle[title], first != model {
                titles[first] = first
                titles[model] = model
            } else if titles[model] == nil {
                firstByTitle[title] = model
                titles[model] = title
            }
        }
        ids = models
        cached = titles
        return titles
    }
}
