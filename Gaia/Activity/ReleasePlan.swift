import Foundation
import GaiaSDK

/// The number belongs to the whole plan, including checks and steps from other repositories.
struct ReleasePlan {
    struct Link: Identifiable {
        let id: Int
        let kind: String
        let repository: String
        let title: String
        let tag: String?
        let commit: String?
        var token: String { "@\(id)" }
    }

    private let fields: [[String]]
    private let requirements: [[Int]?]

    init(_ labels: [String]) {
        let lines = labels.map(Self.split)
        fields = lines.map { $0.command.split(separator: " ").map(String.init) }
        requirements = lines.map(\.dependencies)
    }

    /// Preserve colons within the check name. Only the leading dependency clause is metadata.
    static func split(_ line: String) -> (command: String, dependencies: [Int]?) {
        let pattern = #"^after (?:none|[1-9][0-9]?(?:,[1-9][0-9]?)*): "#
        guard let prefix = line.range(of: pattern, options: .regularExpression) else { return (line, nil) }
        let values = line[prefix].dropFirst(6).dropLast(2)
        let dependencies = values.split(separator: ",").compactMap { Int($0) }
        return (String(line[prefix.upperBound...]), dependencies)
    }

    var kinds: [String] { fields.map { $0.first ?? "" } }

    var writes: Int {
        let commands = Set(Delegation.repositoryOperations + ["workflow", "remind"])
        return kinds.filter(commands.contains).count
    }

    var outputs: [Link] {
        fields.enumerated().compactMap { index, parts in
            guard let kind = parts.first else { return nil }
            let number = index + 1
            if kind == "merge", parts.count == 5, let split = parts[1].lastIndex(of: "#") {
                return Link(id: number, kind: kind, repository: String(parts[1][..<split]),
                            title: "Step \(number) · \(parts[1]) → \(parts[3])", tag: nil, commit: nil)
            }
            if ["draft-release", "tag"].contains(kind), parts.count == 4 {
                return Link(id: number, kind: kind, repository: parts[1],
                            title: "Step \(number) · \(parts[1]) · \(parts[2])", tag: parts[2], commit: parts[3])
            }
            return nil
        }
    }

    var problem: String? {
        let links = outputs
        for (index, parts) in fields.enumerated() {
            guard let kind = parts.first else { continue }
            let step = index + 1
            if let issue = dependencyProblem(step, kind: kind) { return issue }
            guard parts.count >= 3, let commit = Self.commit(parts) else { continue }
            let previous = links.filter { $0.id < step && $0.repository == parts[1] }
            if let issue = referenceProblem(step, parts: parts, commit: commit, previous: previous) { return issue }
        }
        return nil
    }

    private func dependencyProblem(_ step: Int, kind: String) -> String? {
        guard let dependencies = requirements[step - 1] else { return nil }
        if kind == "wait" || !(kind == "appointment" || Delegation.releaseChecks.contains(kind)) {
            return "Step \(step) can’t use an explicit dependency. Only checks and private preparations can."
        }
        if dependencies.contains(where: { $0 >= step }) || Set(dependencies).count != dependencies.count {
            return "Step \(step) must list earlier steps only, each once."
        }
        return nil
    }

    private func referenceProblem(_ step: Int, parts: [String], commit: String, previous: [Link]) -> String? {
        let kind = parts[0]
        if ["tag", "draft-release"].contains(kind), !commit.hasPrefix("@") {
            return "Step \(step) needs a reference to an earlier merge, such as @1."
        }
        if kind == "publish", parts.count == 5, parts[2].hasPrefix("@") || commit.hasPrefix("@"),
           !previous.contains(where: { $0.kind == "draft-release" && $0.token == parts[2] &&
               $0.tag == parts[3] && $0.commit == parts[4] }) {
            return "Step \(step) needs a matching earlier draft from the same repository, tag and commit."
        }
        guard commit.hasPrefix("@") else { return nil }
        guard let merge = previous.first(where: { $0.kind == "merge" && $0.token == commit }) else {
            return "Step \(step) must reference an earlier merge in \(parts[1])."
        }
        if let dependencies = requirements[step - 1], !dependencies.contains(merge.id) {
            return "Step \(step) must include merge step \(merge.id) in its dependencies."
        }
        if ["draft-release", "publish", "dispatch"].contains(kind), parts.count >= 4 {
            let tag = kind == "draft-release" ? parts[2] : parts[3]
            if !previous.contains(where: { $0.kind == "tag" && $0.tag == tag && $0.commit == commit }) {
                return "Add the matching tag for \(parts[1]) before step \(step)."
            }
        }
        return nil
    }

    private static func commit(_ parts: [String]) -> String? {
        switch parts.first {
        case "tag", "draft-release", "dispatch", "publish", "provenance", "published": return parts.last
        case "build", "sync": return parts[2]
        default: return nil
        }
    }
}

enum ReleaseCheck: String, CaseIterable {
    case provenance, sync, published, build

    var title: String {
        switch self {
        case .provenance: return "Verify npm provenance"
        case .sync: return "Check branch commit"
        case .published: return "Check published release"
        case .build: return "Check a build"
        }
    }

    var help: String {
        switch self {
        case .provenance:
            return "Check the public npm package, distribution tag and provenance against this repository and commit. Public npm receives the package name and version."
        case .sync: return "Verify that this branch points to the selected commit."
        case .published: return "Verify publication of the GitHub release at this tag and commit."
        case .build: return "Check the named build on this exact commit."
        }
    }
}
