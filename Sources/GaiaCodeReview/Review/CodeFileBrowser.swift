import GaiaSDK
import SwiftUI

// String equality folds canonically equivalent names. SwiftUI must be able
// to identify each native row independently, even in a single directory.
private extension String {
    var repositoryPathID: Data { Data(utf8) }
}

/// Retained by the editor so Back returns to the same search and page.
@MainActor public final class CodeFileBrowser: ObservableObject {
    fileprivate struct Request: Equatable {
        let direction: CodeFilePage.Direction
        let id = UUID()
    }
    @Published fileprivate var page: CodeFilePage?
    @Published fileprivate var request: Request? = Request(direction: .first)
    @Published fileprivate var problem: String?
    @Published fileprivate var query = "" {
        didSet { if !oldValue.utf8.elementsEqual(query.utf8) { navigate(.first) } }
    }

    public init() {}

    fileprivate func navigate(_ direction: CodeFilePage.Direction) {
        if direction == .first { page = nil }
        problem = nil
        guard query.utf16.count <= CodeFilePage.queryLimit else {
            request = nil
            problem = "Shorten the file search to 512 characters or fewer."
            return
        }
        request = Request(direction: direction)
    }

    fileprivate func load(_ expected: Request, workspace: CodeWorkspaceClient, session: String) async {
        guard request == expected else { return }
        defer { if request == expected && !Task.isCancelled { request = nil } }
        do {
            if expected.direction == .first && !query.isEmpty { try await Task.sleep(for: .milliseconds(250)) }
            guard request == expected else { return }
            let response = try await workspace.filesPage(id: session, query: query, moving: expected.direction, from: page)
            guard request == expected, !Task.isCancelled else { return }
            page = response
        } catch {
            guard request == expected, !Task.isCancelled else { return }
            switch error {
            case NetworkError.httpError(409, _), NetworkError.apiError(409, _, _):
                page = nil
                problem = "The checkout changed. Refresh the file list to start from the first page."
            case NetworkError.missingBearerToken, NetworkError.httpError(401, _), NetworkError.apiError(401, _, _),
                 NetworkError.httpError(403, _), NetworkError.apiError(403, _, _):
                page = nil
                problem = "File access is unavailable. Close the window and check your pairing."
            default:
                problem = "Couldn’t load these files. Check the connection and try again."
            }
        }
    }
}

public struct CodeFileList: View {
    @ObservedObject private var browser: CodeFileBrowser
    private let workspace: CodeWorkspaceClient
    private let session: String
    private let open: (String) -> Void

    public init(browser: CodeFileBrowser, workspace: CodeWorkspaceClient, session: String,
                open: @escaping (String) -> Void) {
        self.browser = browser
        self.workspace = workspace
        self.session = session
        self.open = open
    }

    public var body: some View {
        let request = browser.request
        VStack(spacing: 10) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search all paths", text: $browser.query)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("code.files.search")
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                if !browser.query.isEmpty {
                    Button("Clear search", systemImage: "xmark.circle.fill") { browser.query = "" }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                }
                Divider().frame(height: 18)
                Button("Refresh files", systemImage: "arrow.clockwise") { browser.navigate(.first) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .disabled(request != nil || browser.query.utf16.count > CodeFilePage.queryLimit)
            }
            .padding(10)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            if let problem = browser.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let page = browser.page {
                contents(page)
                    .disabled(request != nil)
                    .id(page.number)
                if page.hasPrevious || page.hasNext {
                    pagination(page)
                }
            } else if request != nil {
                ProgressView(browser.query.isEmpty ? "Loading files…" : "Searching the repository…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { Spacer() }
        }
        .privacySensitive()
        .task(id: request?.id) {
            if let request { await browser.load(request, workspace: workspace, session: session) }
        }
    }

    private func pagination(_ page: CodeFilePage) -> some View {
        let request = browser.request
        return HStack {
            Button("Previous page", systemImage: "chevron.left") { browser.navigate(.previous) }
                .disabled(!page.hasPrevious || request != nil)
                .accessibilityIdentifier("code.files.previous")
            Spacer()
            if request != nil { ProgressView("Loading…").controlSize(.small) }
            else {
                Text("Page \(page.number) · \(page.paths.count) \(page.paths.count == 1 ? "file" : "files")")
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer()
            Button("Next page", systemImage: "chevron.right") { browser.navigate(.next) }
                .disabled(!page.hasNext || request != nil)
                .accessibilityIdentifier("code.files.next")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        #if os(iOS)
        .controlSize(.large)
        #endif
    }

    @ViewBuilder private func contents(_ page: CodeFilePage) -> some View {
        if page.paths.isEmpty {
            if page.query.isEmpty {
                ContentUnavailableView("No files available", systemImage: "folder")
            } else { ContentUnavailableView.search(text: page.query) }
        } else if page.query.isEmpty {
            let root = page.commonDirectory
            VStack(spacing: 6) {
                if let root {
                    Label(root.path, systemImage: "folder")
                        .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                List(root?.children ?? page.nodes, id: \.path.repositoryPathID, children: \.children) { node in
                    if node.children != nil {
                        Label(node.name, systemImage: "folder").font(.body.weight(.medium))
                    } else { row(path: node.path, name: node.name) }
                }
                .listStyle(.plain)
            }
        } else {
            List(page.paths, id: \.repositoryPathID) { path in
                row(path: path, name: path.unicodeScalars.split(separator: "/").last.map(String.init) ?? path)
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func row(path: String, name: String) -> some View {
        Button { open(path) } label: {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: name).font(.system(.callout, design: .monospaced))
                        .lineLimit(1).truncationMode(.middle)
                    if !browser.query.isEmpty, path != name {
                        Text(verbatim: path).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(2).truncationMode(.middle)
                    }
                }
            } icon: { Image(systemName: "doc.text").foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: path))
    }
}
