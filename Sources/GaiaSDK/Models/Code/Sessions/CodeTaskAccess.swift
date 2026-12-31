import Foundation

public enum CodeTaskAccess: String, Codable, Sendable, CaseIterable {
    case read, workspace, full
}

extension CodeCapabilities.Target {
    public var permittedAccess: [CodeTaskAccess] {
        guard let accessModes else { return [.workspace] }
        return CodeTaskAccess.allCases.filter { accessModes.contains($0.rawValue) }
    }

    public var startingBranches: [String] {
        var unique = Set<Data>()
        return ([branch] + (baseBranches ?? [])).filter { !$0.isEmpty && unique.insert(Data($0.utf8)).inserted }
    }
}

extension CodeCapabilities {
    public static let maximumAdditionalRepositories = 15

    public func relatedTargets(for primary: Target) -> [Target] {
        let allowed = Set((primary.relatedTargetIds ?? []).map { Data($0.utf8) })
        return targets.filter { !$0.id.utf8.elementsEqual(primary.id.utf8) && allowed.contains(Data($0.id.utf8)) }
    }

    public func permits(_ workspace: CodeTaskWorkspace, on targetID: String) -> Bool {
        guard available, canCreate, let target = target(id: targetID),
              target.permittedAccess.contains(workspace.accessMode ?? .workspace) else { return false }
        if let base = workspace.baseBranch {
            let advertised = workspace.branchChoices?.permits(base, on: target)
                ?? target.startingBranches.contains { $0.utf8.elementsEqual(base.utf8) }
            guard advertised else { return false }
        }
        if let branch = workspace.branchName {
            guard customBranches == true,
                  CodeTaskBranch.accepts(branch, base: workspace.baseBranch ?? target.branch) else { return false }
        }
        if let ids = workspace.additionalTargetIds {
            let selected = Set(ids.map { Data($0.utf8) })
            guard target.relatedTargetIds != nil, ids.count <= Self.maximumAdditionalRepositories,
                  selected.count == ids.count,
                  selected.isSubset(of: relatedTargets(for: target).map { Data($0.id.utf8) }) else { return false }
        }
        return workspace.accessMode != .read || (workspace.agentWorkspace == nil && workspace.delegation == nil)
    }
}
