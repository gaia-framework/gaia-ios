import GaiaSDK
import SwiftUI

/// Keep hosted results separate from local checks and tied to the pushed SHA.
struct HostedChecksSection: View {
    let api: CodeSessionsClient
    let item: CodeSession
    let sha: String
    let showsCommit: Bool
    @State private var result: CodeHostedChecks?
    @State private var refresh = UUID()
    @State private var failed = false
    @State private var loading = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Section("GitHub checks · Last push") {
            summary
                .task(id: phase == .active ? refresh : nil) {
                    if phase == .active { await load() }
                }
            details
        }
    }

    @ViewBuilder private var summary: some View {
        HStack {
            if showsCommit {
                Text(verbatim: String(sha.prefix(10))).font(.callout.monospaced()).textSelection(.enabled)
            }
            if let result { badge(result.state) }
            if loading { ProgressView().controlSize(.small) }
            Spacer()
            Button("Refresh hosted checks", systemImage: "arrow.clockwise") { refresh = UUID() }
                .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(loading)
        }
        if let current = item.commitSha, current != sha {
            Label("Results are for the last push. The current commit hasn’t been pushed.",
                  systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
        }
        if failed {
            Text("Hosted checks unavailable. Refresh to try again.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var details: some View {
        if let result {
            if !result.checks.isEmpty {
                DisclosureGroup("Checks (\(result.checks.count))") {
                    ForEach(result.checks.indices, id: \.self) { index in
                        let check = result.checks[index]
                        LabeledContent { badge(check.status) } label: { Text(verbatim: check.name) }
                    }
                }
            } else { Text("No checks reported.").foregroundStyle(.secondary) }
            if result.truncated { Text("Only some checks are shown.").font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private func badge(_ status: String) -> some View {
        switch status {
        case "passed": return Label("Passed", systemImage: "checkmark.circle.fill").foregroundStyle(Color.green)
        case "failed": return Label("Failed", systemImage: "xmark.circle.fill").foregroundStyle(Color.red)
        case "pending": return Label("Pending", systemImage: "clock").foregroundStyle(Color.secondary)
        case "skipped": return Label("Skipped", systemImage: "minus.circle").foregroundStyle(Color.secondary)
        default: return Label("Unknown", systemImage: "questionmark.circle").foregroundStyle(Color.secondary)
        }
    }

    private func load() async {
        do {
            repeat {
                loading = true
                let latest = try await api.hostedChecks(for: item)
                try Task.checkCancellation()
                result = latest
                failed = false
                loading = false
                if latest.state != "pending" { return }
                try await Task.sleep(for: .seconds(30))
            } while !Task.isCancelled
        } catch {
            guard !Task.isCancelled else { return }
            result = nil
            failed = true
            loading = false
        }
    }
}
