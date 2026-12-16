import GaiaSDK
import SwiftUI

struct ActivityReferenceView: View {
    let api: ActivityClient
    let assignment: Delegation?
    let scope: InsightScope
    let onResolve: (ActivitySelection.Draft) -> Void
    @Environment(\.scenePhase) private var phase
    @State private var session = UUID()
    @State private var sequence = 0
    @State private var selection: ActivitySelection?
    @State private var url = ""
    @State private var busy = false
    @State private var issue: String?

    var body: some View {
        Section {
            if let selection {
                Text(verbatim: selection.title).font(.headline)
                Text("Expires \(InsightClock.display(selection.expiresAt))").foregroundStyle(.secondary)
                Button("Use in draft") { Task { await resolve(selection) } }
                    .accessibilityIdentifier("activity.useSelection")
                Button("Cancel", role: .cancel) { clear() }
            } else if assignment != nil {
                Button("Use this plan", systemImage: "doc.on.doc") { Task { await select() } }
                    .accessibilityIdentifier("activity.usePlan")
            } else {
                DisclosureGroup("Add a GitHub link") {
                    PasteButton(payloadType: URL.self) { links in
                        guard phase == .active, links.count == 1, let link = links.first,
                              let sanitized = ActivityClient.githubLink(link.absoluteString) else {
                            issue = "Paste one GitHub pull request or release link."
                            return
                        }
                        issue = nil
                        url = sanitized
                    }
                    .accessibilityIdentifier("activity.paste")
                    TextField("Pull request or release URL", text: $url)
                        .accessibilityIdentifier("activity.link")
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button("Preview check") { Task { await select() } }
                        .accessibilityIdentifier("activity.previewLink")
                        .disabled(ActivityClient.githubLink(url) == nil)
                    Text("Only the GitHub repository and pull or release path are sent. Query parameters and fragments stay off the server.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let issue { Text(issue).foregroundStyle(.secondary) }
            if busy { ProgressView() }
        } footer: {
            if assignment != nil {
                Text("Copy the objective and steps into a new draft. Permissions and approvals stay with this assignment.")
            }
        }
        .disabled(busy)
        .onDisappear { clear() }
        .onChange(of: phase) { if phase != .active { clear() } }
        .onChange(of: scope) { clear() }
        .onChange(of: assignment?.item.revision) { clear() }
        .task(id: selection?.expiresAt) {
            guard let selection, let deadline = InsightClock.date(selection.expiresAt) else { return }
            do { try await Task.sleep(for: .seconds(max(0, min(60, deadline.timeIntervalSinceNow)))) }
            catch { return }
            clear()
            issue = "Selection expired. Select it again to make a new draft."
        }
    }

    private func select() async {
        guard !busy, phase == .active else { return }
        issue = nil
        busy = true
        let origin = session
        sequence += 1
        defer { busy = false }
        do {
            let target: ActivityClient.Reference = assignment.map(ActivityClient.Reference.assignment)
                ?? .github(url, scope)
            url = ""
            let value = try await api.select(target, session: origin, sequence: sequence)
            guard session == origin, phase == .active else { _ = try? await api.clear(value); return }
            selection = value
        } catch {
            if session == origin { issue = ActivityProblem.message(error) }
        }
    }

    private func resolve(_ value: ActivitySelection) async {
        guard !busy, phase == .active else { return }
        let origin = session
        busy = true
        defer { busy = false }
        do {
            let resolved = try await api.resolve(value)
            guard origin == session, phase == .active else { return }
            selection = nil
            onResolve(resolved)
        } catch {
            guard origin == session else { return }
            clear()
            issue = "Selection unavailable or changed. Refresh and select it again."
        }
    }

    private func clear() {
        if let selection { Task { _ = try? await api.clear(selection) } }
        url = ""
        issue = nil
        selection = nil
        sequence = 0
        session = UUID()
    }
}
