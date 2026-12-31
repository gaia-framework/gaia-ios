import GaiaSDK
import SwiftUI

/// Construct only an editable step. The server resolves targets before the owner can grant anything.
struct RepositoryStepPicker: View {
    let access: DelegationCapabilities
    let steps: [String]
    let allowPreparation: Bool
    let allowWrites: Bool
    let append: (String) -> Void

    var body: some View {
        DisclosureGroup("Add a repository step") {
            if allowPreparation {
                NavigationLink {
                    RepositoryStepForm(operation: nil, fullResolver: access.resolverAvailable == true, steps: steps, append: append)
                } label: {
                    Label("Prepare dependency changes", systemImage: "doc.badge.gearshape")
                }
                .accessibilityIdentifier("activity.preparePatch")
            }
            ForEach(ReleaseCheck.allCases, id: \.self) { check in
                NavigationLink(check.title) {
                    RepositoryStepForm(operation: nil, check: check, fullResolver: false, steps: steps, append: append)
                }
                .accessibilityIdentifier("activity.check." + check.rawValue)
            }
            if allowWrites {
                ForEach(ReleaseOperation.allCases.filter { access.permitsApproval($0.rawValue) }, id: \.self) { operation in
                    NavigationLink(operation.title) {
                        RepositoryStepForm(operation: operation, fullResolver: false, steps: steps, append: append)
                    }
                    .accessibilityIdentifier("activity.operation." + operation.rawValue)
                }
            }
        }
    }
}

private enum RepositoryField: String {
    case repository = "Repository"
    case commit = "Commit SHA"
    case head = "Head SHA"
    case base = "Base SHA"
    case path = "Workspace path"
    case pins = "Packages"
    case pin = "Package and version"
    case channel = "npm distribution tag"
    case checkName = "Check name"
    case newBranch = "New branch"
    case assignment = "Assignment ID"
    case step = "Step number"
    case patchBranch = "New branch for patch"
    case pull = "Pull request number"
    case baseBranch = "Target branch"
    case draft = "Draft release ID"
    case workflow = "Workflow ID"
    case tag = "Tag"
    case run = "Run ID"
    case attempt = "Current attempt"

    var prompt: String {
        switch self {
        case .repository: return "owner/repo"
        case .commit, .head, .base: return "40 lowercase hexadecimal characters"
        case .path: return "Leave blank for the root"
        case .pins: return "name@1.2.3"
        case .pin: return "@scope/name@1.2.3"
        case .channel: return "latest"
        case .checkName: return "Build and test"
        case .newBranch: return "release/1.2.3"
        case .patchBranch: return "gaia/update-sdk"
        case .baseBranch: return "main"
        case .tag: return "v1.2.3"
        case .assignment: return "From the verified private patch"
        default: return "Number"
        }
    }

    func valid(_ value: String) -> Bool {
        if self == .path && value.isEmpty { return true }
        guard !value.isEmpty, !value.contains(where: \.isNewline) else { return false }
        if self == .pins || self == .checkName { return true }
        guard !value.contains(where: \.isWhitespace) else { return false }
        switch self {
        case .repository:
            return value.range(of: #"^[a-zA-Z0-9_-]{1,100}/[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,99}$"#, options: .regularExpression) != nil
        case .commit, .head, .base: return value.count == 40 && value.allSatisfy { $0.isASCII && $0.isHexDigit && !$0.isUppercase }
        case .assignment: return UUID(uuidString: value) != nil
        case .pin: return DependencyPins.parse(value, fullResolver: false) != nil
        case .channel: return value.range(of: #"^[a-z][a-z0-9._-]{0,39}$"#, options: .regularExpression) != nil
        case .step, .pull, .draft, .workflow, .run, .attempt:
            let digits = if self == .pull {
                9
            } else if self == .attempt { 4 } else { 15 }
            guard value.count <= digits, value.first != "0", value.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
            return self != .step || (Int(value) ?? 17) <= 16
        case .patchBranch: return PatchProposal.valid(branch: value)
        case .newBranch:
            let prefix = String(value.prefix(while: { $0 != "/" }))
            return ["gaia", "release", "hotfix"].contains(prefix)
                && PatchProposal.valid(branch: "gaia" + value.dropFirst(prefix.count))
        default: return true
        }
    }
}

enum DependencyPins {
    static func parse(_ input: String, fullResolver: Bool) -> String? {
        let pins = input.split(separator: " ")
        guard !input.contains(where: \.isNewline), (1...(fullResolver ? 6 : 1)).contains(pins.count) else { return nil }
        let syntax = #"^(?:@[a-z0-9][a-z0-9._-]*/)?[a-z0-9][a-z0-9._-]*@[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}(?:-[a-zA-Z0-9][a-zA-Z0-9.-]*)?$"#
        var names = Set<String>()
        for token in pins {
            let pin = String(token)
            guard pin.range(of: syntax, options: .regularExpression) != nil,
                  let separator = pin.lastIndex(of: "@"),
                  names.insert(String(pin[..<separator])).inserted else { return nil }
        }
        return pins.joined(separator: " ")
    }
}

private struct RepositoryStepForm: View {
    let operation: ReleaseOperation?
    var check: ReleaseCheck?
    let fullResolver: Bool
    let steps: [String]
    let append: (String) -> Void
    @State private var values: [RepositoryField: String] = [:]
    @FocusState private var editing: RepositoryField?
    @Environment(\.dismiss) private var dismiss

    private var fields: [RepositoryField] {
        if let check {
            switch check {
            case .provenance: return [.pin, .channel, .commit]
            case .published: return [.tag, .commit]
            case .sync: return [.commit, .baseBranch]
            case .build: return [.commit, .checkName]
            }
        }
        switch operation {
        case nil: return fullResolver ? [.commit, .path, .pins] : [.commit, .pins]
        case .branch: return [.commit, .newBranch]
        case .applyPatch: return [.assignment, .step, .patchBranch]
        case .merge: return [.pull, .head, .baseBranch, .base]
        case .tag, .draftRelease: return [.tag, .commit]
        case .publish: return [.draft, .tag, .commit]
        case .dispatch: return [.workflow, .tag, .commit]
        case .rerun: return [.run, .attempt, .commit]
        }
    }

    private func value(_ field: RepositoryField) -> String {
        values[field, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var allowsLink: Bool {
        check != nil || [.tag, .draftRelease, .publish, .dispatch].contains(operation)
    }

    private func valid(_ field: RepositoryField) -> Bool {
        let input = value(field)
        if input.hasPrefix("@"), field == .draft || (field == .commit && allowsLink) {
            return input.range(of: #"^@(?:[1-9]|1[0-6])$"#, options: .regularExpression) != nil
        }
        if field == .commit && (operation == .draftRelease || operation == .tag) { return false }
        return field.valid(input)
    }

    private var outputs: [ReleasePlan.Link] {
        let available = ReleasePlan(steps).outputs
        switch operation {
        case .publish: return available.filter { $0.kind == "draft-release" }
        case .dispatch, .draftRelease: return available.filter { $0.kind == "tag" }
        default: return available.filter { $0.kind == "merge" }
        }
    }

    private var linkingHint: String {
        switch operation {
        case .publish: return "Add a draft release first or enter an existing draft ID and commit SHA."
        case .draftRelease: return "Add a tag step first, then select it here."
        case .dispatch: return "Add a tag step first or enter an existing tag and commit SHA."
        case .tag: return "Add a merge step first, then select the merge result here."
        default: return "Enter an exact commit or add a merge step first to use its result."
        }
    }

    @ViewBuilder private var linkedStep: some View {
        if allowsLink {
            Section {
                if outputs.isEmpty {
                    Text(linkingHint)
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    Menu {
                        ForEach(outputs) { item in
                            Button(item.title) {
                                values[.repository] = item.repository
                                values[.commit] = item.commit ?? item.token
                                if let tag = item.tag {
                                    values[.tag] = tag
                                    if item.kind == "draft-release" { values[.draft] = item.token }
                                } else if value(.draft).hasPrefix("@") {
                                    values[.draft] = ""
                                }
                            }
                        }
                    } label: {
                        Label("Use an earlier result", systemImage: "link")
                    }
                    .accessibilityIdentifier("activity.linkOutput")
                }
            } footer: {
                Text("A reference such as @1 uses the verified result of step 1 in the same repository.")
            }
        }
    }

    private var candidate: String? {
        guard ([.repository] + fields).allSatisfy(valid) else { return nil }
        if operation == .merge && value(.head) == value(.base) { return nil }
        var target = value(.repository)
        if operation == .merge { target += "#" + value(.pull) }
        var args = fields.filter { $0 != .pull && $0 != .pins }.map(value).filter { !$0.isEmpty }
        if operation == nil && check == nil {
            guard let pins = DependencyPins.parse(value(.pins), fullResolver: fullResolver) else { return nil }
            args.append(pins)
        }
        return ([operation?.rawValue ?? check?.rawValue ?? "patch", target] + args).joined(separator: " ")
    }

    private func title(_ field: RepositoryField) -> String {
        if field == .commit && (operation == .draftRelease || operation == .tag) { return "Merge step" }
        if field == .commit && allowsLink { return "Commit SHA or merge step" }
        if field == .draft { return "Draft ID or draft step" }
        return field.rawValue
    }

    private func formatHint(_ field: RepositoryField) -> String {
        if field == .commit && allowsLink {
            if operation == .draftRelease || operation == .tag { return "Use an earlier merge step such as @1." }
            return "Enter a full commit SHA or an earlier merge step such as @1."
        }
        switch field {
        case .path: return "Enter a single path without spaces, or leave it blank for the root."
        case .assignment: return "Enter the assignment ID from a verified private patch."
        case .step: return "Enter a step number from 1 to 16."
        case .draft: return "Enter a draft ID or an earlier draft step such as @1."
        default: return "Use the format " + field.prompt
        }
    }

    var body: some View {
        let proposed = candidate
        let problem = proposed.flatMap { command -> String? in
            let limit = check == nil ? 512 : 240
            if command.utf16.count > limit {
                return "Shorten this step to \(limit) characters including the repository and command."
            }
            return ReleasePlan(steps + [command]).problem
        }
        let command = problem == nil ? proposed : nil
        Form {
            linkedStep
            Section {
                ForEach([RepositoryField.repository] + fields, id: \.self) { field in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title(field))
                            .font(.subheadline.weight(.medium))
                        let text = Binding(get: { values[field, default: ""] }, set: { values[field] = $0 })
                        TextField(field == .commit && allowsLink ? "@1" : field.prompt, text: text, axis: .vertical)
                            .lineLimit(1...6)
                            .focused($editing, equals: field)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityLabel(title(field))
                            .accessibilityIdentifier("activity.repository." + field.rawValue)
                        if editing != field, !value(field).isEmpty, !valid(field) {
                            Label(formatHint(field), systemImage: "info.circle").font(.footnote)
                        }
                    }
                }
            } footer: {
                if let operation {
                    Text(operation.risk)
                } else if let check {
                    Text(check.help)
                } else {
                    Text(fullResolver
                         ? "Enter up to six packages separated by spaces. Exact versions replace direct ranges. Resolving dependencies can send package names and versions to public npm."
                         : "Enter one root npm dependency and its exact version. GAIA will query public npm.")
                }
            }
            Section {
                if let command {
                    Text(verbatim: command).font(.footnote.monospaced()).textSelection(.enabled)
                } else if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle").font(.footnote)
                } else if operation == .merge, valid(.head), value(.head) == value(.base) {
                    Label("Head and base commits must be different.", systemImage: "info.circle").font(.footnote)
                } else if check != nil {
                    Text("Use an exact commit or a matching earlier merge from this plan.").font(.footnote)
                } else if let operation {
                    Text(verbatim: operation.example).font(.footnote.monospaced()).foregroundStyle(.secondary)
                } else if !value(.pins).isEmpty && DependencyPins.parse(value(.pins), fullResolver: fullResolver) == nil {
                    Label("List each package once, with an exact version such as ui-kit@2.1.0.", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                }
                Button("Add step") {
                    guard let command else { return }
                    append(command)
                    dismiss()
                }
                .disabled(command == nil)
                .accessibilityIdentifier("activity.repository.add")
            } footer: {
                Text("This adds one editable step. No action is authorized.")
            }
        }
        .privacySensitive()
        .gaiaReadableListContent()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(operation?.title ?? check?.title ?? "Prepare dependencies")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if editing != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Hide keyboard", systemImage: "keyboard.chevron.compact.down") { editing = nil }
                        .accessibilityIdentifier("activity.repository.dismissKeyboard")
                }
            }
        }
    }
}
