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

    init(_ labels: [String]) {
        fields = labels.map { label in
            let line = label.hasPrefix("after ") ? label.components(separatedBy: ": ").dropFirst().joined(separator: ": ") : label
            return line.split(separator: " ").map(String.init)
        }
    }

    var writes: Int {
        let commands = Set(Delegation.repositoryOperations + ["workflow", "remind"])
        return fields.filter { commands.contains($0.first ?? "") }.count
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
        for (index, parts) in fields.enumerated() where parts.count >= 3 {
            let previous = links.filter { $0.id <= index && $0.repository == parts[1] }
            let step = index + 1
            let kind = parts[0]
            guard let commit = Self.commit(parts) else { continue }
            if ["tag", "draft-release"].contains(kind), !commit.hasPrefix("@") {
                return "Step \(step) needs a reference to an earlier merge, such as @1."
            }
            if kind == "publish", parts.count == 5, parts[2].hasPrefix("@") || commit.hasPrefix("@"),
               !previous.contains(where: { $0.kind == "draft-release" && $0.token == parts[2] &&
                   $0.tag == parts[3] && $0.commit == parts[4] }) {
                return "Step \(step) needs a matching earlier draft from the same repository, tag and commit."
            }
            guard commit.hasPrefix("@") else { continue }
            if !previous.contains(where: { $0.kind == "merge" && $0.token == commit }) {
                return "Step \(step) must reference an earlier merge in \(parts[1])."
            }
            if ["draft-release", "publish", "dispatch"].contains(kind), parts.count >= 4 {
                let tag = kind == "draft-release" ? parts[2] : parts[3]
                if !previous.contains(where: { $0.kind == "tag" && $0.tag == tag && $0.commit == commit }) {
                    return "Add the matching tag for \(parts[1]) before step \(step)."
                }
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
