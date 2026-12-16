import Foundation
import GaiaSDK

/// A shortcut to a new review-only proposal in the original scope. No approval transfers.
struct PatchProposal {
    let repository: String
    let assignment: String
    let number: Int
    let sourceLabel: String

    init?(source: Delegation, index: Int) {
        guard source.item.status == "completed", !source.item.needsYou, UUID(uuidString: source.id) != nil,
              source.steps.indices.contains(index), source.steps[index].verifiedPatch != nil else { return nil }
        let label = source.steps[index].label
        let parts = (label.components(separatedBy: ": ").last ?? label).split(separator: " ")
        guard parts.count >= 4, parts[0] == "patch", parts[1].split(separator: "/").count == 2,
              parts[2].count == 40, parts[2].allSatisfy(\.isHexDigit),
              !label.contains(where: \.isNewline) else { return nil }
        repository = String(parts[1])
        assignment = source.id
        number = index + 1
        sourceLabel = label
    }

    var branchName: String { "deps-\(assignment.prefix(8))-\(number)" }
    var objective: String { "Apply prepared dependencies in " + repository }

    func label(branch: String) -> String {
        "apply-patch \(repository) \(assignment) \(number) \(branch)"
    }

    func labels(branch: String, target: String?) -> [String] {
        let apply = label(branch: branch)
        guard let target else { return [apply] }
        return [apply, "draft-pr \(repository) \(branch) \(target)"]
    }

    static func valid(target: String, from branch: String) -> Bool {
        guard target != branch, branch.count <= 91, target.count <= 91, !target.contains("..") else { return false }
        return target.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && !part.hasPrefix(".") && !part.hasSuffix(".") && !part.hasSuffix(".lock")
                && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_.-".contains($0)) }
        }
    }

    static func valid(branch: String) -> Bool {
        let parts = branch.split(separator: "/", omittingEmptySubsequences: false)
        guard (2...5).contains(parts.count), parts.first == "gaia" else { return false }
        return parts.dropFirst().allSatisfy { part in
            guard !part.isEmpty, part.count <= 80, !part.contains(".."), !part.hasSuffix("."),
                  !part.hasSuffix(".lock"), part.first != "-", part.first != "." else { return false }
            return part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_.-".contains($0)) }
        }
    }
}
