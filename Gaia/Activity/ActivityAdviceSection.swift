import GaiaSDK
import SwiftUI

/// Evidence opens in the existing sheet's navigation stack, keeping unsaved edits in place.
struct ActivityAdviceSection: View {
    @ObservedObject var model: ActivityContinuityModel
    let state: ActivityContinuity
    let source: ActivityAdviceSource
    let draft: [String]?
    let limit: Int
    let add: (String) -> Void
    let dismiss: (String) -> Void

    @State private var request: UUID?
    @State private var answer: ActivityAdvice?
    @State private var message: String?

    private static func buildTarget(_ text: String) -> (repository: String, commit: String, name: String)? {
        let build = #"^build [A-Za-z0-9_-]{1,100}/[A-Za-z0-9_][A-Za-z0-9_.-]{0,99} [a-f0-9]{40} \S+(?: \S+)*$"#
        guard text.utf16.count <= 240,
              text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              text.range(of: build, options: .regularExpression) != nil else { return nil }
        let words = text.split(separator: " ", maxSplits: 3)
        guard words.count == 4 else { return nil }
        return (String(words[1]), String(words[2]), String(words[3]))
    }

    static func canAppend(_ text: String, to lines: [String], limit: Int) -> Bool {
        guard lines.count < limit, let target = buildTarget(text),
              !lines.contains(where: { ReleasePlan.split($0).command == text }) else { return false }
        // Require one unambiguous target in the actual editable draft. An old check
        // for another repository or revision is never a basis for a new line.
        let pins = Set(lines.compactMap { line -> Substring? in
            let step = ReleasePlan.split(line).command.split(separator: " ")
            guard step.count >= 3 else { return nil }
            switch step[0] {
            case "sync", "build", "dependency": return step[1] == target.repository ? step[2] : nil
            case "published", "provenance": return step[1] == target.repository ? step.last : nil
            case "merged": return step[1].split(separator: "#").first.map(String.init) == target.repository ? step.last : nil
            default: return nil
            }
        })
        return pins == [Substring(target.commit)] && ReleasePlan(lines + [text]).problem == nil
    }

    var body: some View {
        Section {
            if let answer {
                Text(verbatim: answer.title).font(.headline)
                Text(verbatim: answer.detail)
                DisclosureGroup("Review evidence") {
                    ForEach(answer.examples) { example in
                        NavigationLink {
                            AdviceEvidence(model: model, state: state, example: example)
                        } label: {
                            Label(example.title, systemImage: "doc.text.magnifyingglass")
                        }
                    }
                }
                .accessibilityIdentifier("activity.advice.evidence")
                if let check = answer.check {
                    suggestedCheck(check)
                }
                Button("Dismiss advice") { dismiss(answer.id) }
                    .accessibilityIdentifier("activity.advice.dismiss")
            } else if request != nil {
                ProgressView("Checking past outcomes…")
            } else {
                if let message { Text(message).font(.subheadline).foregroundStyle(.secondary) }
                Button("Check past outcomes", systemImage: "clock.arrow.circlepath") {
                    message = nil
                    request = UUID()
                }
                .accessibilityIdentifier("activity.advice.check")
            }
        } header: {
            Text("Based on previous work")
        } footer: {
            if answer?.check != nil, draft == nil {
                Text("Preview the steps to review possible checks in an editable draft. This won’t change a saved routine.")
            }
        }
        .task(id: request) {
            guard let token = request else { return }
            let input = source
            defer { if request == token { request = nil } }
            do {
                let result = try await model.advice(for: input, on: state)
                guard token == request, !Task.isCancelled else { return }
                answer = result
                if result == nil { message = "No supported suggestion for this work." }
            } catch {
                guard token == request, !Task.isCancelled else { return }
                message = "Couldn’t verify past outcomes. Refresh Activity and try again."
            }
        }
        .onChange(of: source) { clear() }
        .onChange(of: draft) { clear() }
        .onChange(of: model.stale) { if model.stale { clear() } }
    }

    @ViewBuilder private func suggestedCheck(_ check: String) -> some View {
        if let target = Self.buildTarget(check) {
            DisclosureGroup {
                Text(verbatim: check)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Label(target.name, systemImage: "hammer")
                    Text(verbatim: "\(target.repository) · \(target.commit.prefix(8))")
                        .font(.subheadline.monospaced()).foregroundStyle(.secondary)
                }
                .padding(.vertical, 3)
            }
            .accessibilityIdentifier("activity.advice.target")
            .accessibilityHint("Shows the full build check and commit")
            if let draft {
                if Self.canAppend(check, to: draft, limit: limit) {
                    Button("Add check to draft", systemImage: "plus.circle") { add(check) }
                        .accessibilityIdentifier("activity.advice.add")
                        .accessibilityHint("Adds a single check for review. No work starts.")
                } else {
                    Text("This check can’t be added. Review the draft’s steps, repository and commit.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        } else {
            Text(verbatim: check).font(.callout.monospaced()).textSelection(.enabled)
        }
    }

    private func clear() {
        request = nil
        answer = nil
        message = nil
    }
}

private struct AdviceEvidence: View {
    @ObservedObject var model: ActivityContinuityModel
    let state: ActivityContinuity
    let example: ActivityAdvice.Example
    @Environment(\.scenePhase) private var phase
    @State private var evidence: Delegation?
    @State private var unavailable = false

    var body: some View {
        List {
            if phase == .active, model.current, model.canEdit, model.scope == state.scope,
               model.state?.briefing.revision == state.briefing.revision, !unavailable {
                if let value = evidence {
                    Section {
                        Text(verbatim: value.objective).font(.headline)
                        LabeledContent("Status", value: ActivityItem.displayStatus(value.item.status))
                        if let result = value.result { Text(verbatim: result) }
                    }
                    Section("Steps") {
                        ForEach(Array(value.steps.enumerated()), id: \.offset) { _, step in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: step.readableLabel).font(.headline)
                                Text(verbatim: step.status.capitalized)
                                if !step.detail.isEmpty { Text(verbatim: step.detail).font(.subheadline) }
                                if let date = step.verifiedAt {
                                    Label("Verified \(InsightClock.display(date))", systemImage: "checkmark.seal")
                                }
                            }
                        }
                    }
                } else { ProgressView("Checking evidence…") }
            } else { Text("These assignment details are no longer available. Review the latest Activity.") }
        }
        .gaiaReadableListContent()
        .privacySensitive()
        .navigationTitle("Outcome evidence")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: phase) {
            evidence = nil
            guard phase == .active else { return }
            unavailable = false
            do { evidence = try await model.evidence(for: example, on: state) }
            catch { if !Task.isCancelled { unavailable = true } }
        }
    }
}
