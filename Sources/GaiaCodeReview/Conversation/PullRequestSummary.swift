import GaiaSDK
import SwiftUI

private struct VerifiedPullRequests: EnvironmentKey {
    static let defaultValue: Set<URL> = []
}

extension EnvironmentValues {
    var verifiedPullRequests: Set<URL> {
        get { self[VerifiedPullRequests.self] }
        set { self[VerifiedPullRequests.self] = newValue }
    }
}

public extension View {
    /// Only destinations verified against this session can become links.
    func codeReplyLinks(for session: CodeSession) -> some View {
        var links = Set(session.relatedTasks?.compactMap(\.githubPullRequestURL) ?? [])
        if let own = session.githubPullRequestURL { links.insert(own) }
        return environment(\.verifiedPullRequests, links)
    }
}

/// A narrow Markdown subset for the assistant's repository table. Fall back
/// to ordinary inert text if any destination or column doesn't match.
struct PullRequestSummary: Sendable {
    struct Entry: Identifiable, Sendable {
        let repository: String
        let url: URL
        let status: String
        var id: URL { url }
    }

    let rows: [Entry]

    init?(_ source: String, verified: Set<URL>) {
        guard !verified.isEmpty, source.utf8.count <= 32_768 else { return nil }
        let lines = source.split(whereSeparator: \.isNewline)
        guard lines.count >= 3, lines.count <= verified.count + 2 else { return nil }
        let columns = Self.cells(lines[0]).map { $0.lowercased() }
        guard columns.count == 3, ["repo", "repository"].contains(columns[0]),
              ["pr", "pull request"].contains(columns[1]), ["state", "status"].contains(columns[2])
        else { return nil }
        let separator = Self.cells(lines[1])
        guard separator.count == 3,
              separator.allSatisfy({ $0.contains("---") && $0.allSatisfy { $0 == "-" || $0 == ":" } })
        else { return nil }
        var entries = [Entry]()
        var seen = Set<URL>()
        for line in lines.dropFirst(2) {
            let fields = Self.cells(line)
            guard fields.count == 3, !fields[0].isEmpty, !fields[2].isEmpty,
                  let url = verified.first(where: { fields[1] == "[#\($0.lastPathComponent)](\($0.absoluteString))" }),
                  seen.insert(url).inserted else { return nil }
            entries.append(Entry(repository: fields[0], url: url, status: fields[2]))
        }
        rows = entries
    }

    private static func cells(_ line: Substring) -> [String] {
        let text = line.trimmingCharacters(in: .whitespaces)
        return text.trimmingCharacters(in: CharacterSet(charactersIn: "|"))
            .split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

struct PullRequestSummaryView: View {
    let summary: PullRequestSummary

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
            GridRow {
                Text("Repository")
                Text("PR")
                Text("Status")
            }
            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            ForEach(summary.rows) { row in
                Divider().gridCellUnsizedAxes(.horizontal)
                GridRow {
                    Text(verbatim: row.repository)
                    Link("#\(row.url.lastPathComponent)", destination: row.url)
                        .fixedSize()
                        .help(row.url.absoluteString)
                        .accessibilityLabel("Open \(row.url.absoluteString)")
                    Text(verbatim: row.status)
                }
            }
        }
        .font(.callout)
        .textSelection(.enabled)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("code.reply.pullRequests")
    }
}
