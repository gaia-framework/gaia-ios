import GaiaSDK
import SwiftUI

@MainActor
final class PatchViewModel: ObservableObject {
    // A nil scope compares two explicit revisions instead of a named server scope.
    @Published var scope: CodeDiffScope? = .branch {
        didSet {
            guard oldValue != scope else { return }
            generation = UUID()
            patch = nil
            hunks.removeAll()
        }
    }
    @Published var start = ""
    @Published var end = ""

    func endpoints(in revisions: [String]) -> (String, String) {
        let from = revisions.contains(start) ? start : revisions.first ?? ""
        let to = revisions.contains(end) && end != from ? end : revisions.last(where: { $0 != from }) ?? ""
        return (from, to)
    }

    @Published var hunks = [Int: CodeHunk]()
    @Published var collapsed = Set<Int>()
    @Published var shownLines = [Int: Int]()
    @Published var patch: CodePatch?
    @Published var error: String?
    @Published var pending = false
    @Published var filter = "" { didSet { visibleCount = 30 } }
    @Published var visibleCount = 30
    private var generation = UUID()

    func load(api: CodeSessionsClient, session: CodeSession, scoped: Bool, catalog: CodeCapabilities) async {
        let token = UUID()
        generation = token
        patch = nil
        hunks.removeAll()
        error = nil
        collapsed.removeAll()
        shownLines.removeAll()
        filter = ""
        do {
            let review: CodeSession.Review
            if scope == nil {
                let (from, to) = endpoints(in: catalog.revisions(in: session))
                review = try await api.range(in: session, from: from, to: to, capabilities: catalog)
            } else if scoped, let scope {
                review = try await api.diff(id: session.id, scope: scope)
            } else if let current = session.review {
                review = current
            } else {
                throw NetworkError.invalidResponse
            }
            let (parsed, selections) = await Task.detached(priority: .userInitiated) { [scope] in
                let patch = CodePatch(review)
                return (patch, scope.map { patch.stageableHunks(scope: $0, in: session, capabilities: catalog) } ?? [:])
            }.value
            guard generation == token && !Task.isCancelled else { return }
            if parsed.files.count > 30 {
                collapsed = Set(parsed.files.map(\.id))
            }
            patch = parsed
            hunks = selections
            if review.truncated { error = "Only part of this diff is available." }
        } catch {
            guard generation == token && !Task.isCancelled else { return }
            self.error =
                scope == .last
                ? "The last turn has no saved comparison." : "Couldn’t load changes. Refresh this session."
        }
    }
}

extension CodeDiffScope {
    var title: String {
        switch self {
        case .branch: "Branch"
        case .last: "Last turn"
        case .uncommitted: "Uncommitted"
        case .unstaged: "Unstaged"
        case .staged: "Staged"
        case .committed: "Committed"
        }
    }
}

struct CommentAnchor {
    let path: String
    let line: Int
}

struct PatchReview: View {
    let api: CodeSessionsClient
    let session: CodeSession
    let catalog: CodeCapabilities
    let workspace: CodeWorkspaceClient?
    let isInspector: Bool
    let comment: (CommentAnchor) -> Void
    let updated: (CodeSession?) -> Void

    @StateObject private var model = PatchViewModel()
    private struct StageIntent {
        let scope: CodeDiffScope
        let path: String
        let hunk: CodeHunk?
        let requestId = UUID()
        var verb: String { scope == .unstaged ? "Stage" : "Unstage" }
        var title: String { verb + (hunk == nil ? " this file?" : " this hunk?") }
    }
    @State private var staging: StageIntent?
    @State private var wrapsLines = true
    @State private var options = CodePatch.DisplayOptions()
    @State private var wide = false
    @ScaledMetric(relativeTo: .caption) private var gutterWidth: CGFloat = 30

    private var display: CodePatch.DisplayOptions {
        var display = options
        display.split = options.split && wide && !typeSize.isAccessibilitySize
        return display
    }

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.colorSchemeContrast) private var contrast
    private var scoped: Bool { session.state == "review" && catalog.reviewScopes == true }

    private var revisions: [String] {
        workspace != nil && api.isPaired ? catalog.revisions(in: session) : []
    }

    private func revisionLabel(_ id: String) -> String {
        let prefix: String
        if id == session.review?.base {
            prefix = "Base"
        } else if id == session.review?.revision {
            prefix = "Current"
        } else if id == session.commitSha {
            prefix = "Commit"
        } else {
            prefix = "Checkpoint"
        }
        return "\(prefix) · \(id.prefix(12))"
    }

    @ViewBuilder private var rangeControls: some View {
        let (from, to) = model.endpoints(in: revisions)
        Picker("From", selection: Binding(get: { from }, set: { model.start = $0 })) {
            ForEach(revisions, id: \.self) { Text(revisionLabel($0)).tag($0) }
        }
        Picker("To", selection: Binding(get: { to }, set: { model.end = $0 })) {
            ForEach(revisions.filter { $0 != from }, id: \.self) { Text(revisionLabel($0)).tag($0) }
        }
        Text("Read-only comparison · staging and line comments are unavailable here.")
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private var displayMenu: some View {
        Menu {
            Section {
                Toggle("Side by side", isOn: $options.split)
                Toggle("Wrap inline changes", isOn: $wrapsLines)
                Toggle("Highlight changed words", isOn: $options.highlightWords)
            }
            Section("Filters") {
                Toggle("Hide whitespace-only edits", isOn: $options.hideWhitespace)
                Toggle("Hide import lines", isOn: $options.hideImports)
            }
        } label: {
            Label(
                "Diff display",
                systemImage: options.filtersActive ? "line.3.horizontal.decrease.circle.fill" : "slider.horizontal.3"
            )
                .labelStyle(.iconOnly)
        }
        .help("Diff display")
        .accessibilityValue(options.filtersActive ? "Filtered" : "All lines")
        .accessibilityIdentifier("review.diff.display")
    }

    @ViewBuilder private var displayNotes: some View {
        if options.split && !display.split {
            Label("Showing inline changes to fit this view.", systemImage: "rectangle.split.2x1")
                .font(.caption).foregroundStyle(.secondary)
        }
        if options.filtersActive {
            VStack(alignment: .leading, spacing: 6) {
                Label("Lines may be hidden. Counts and commits still include all changes.",
                      systemImage: "line.3.horizontal.decrease.circle")
                    .font(.caption).foregroundStyle(.secondary)
                if model.scope == .staged || model.scope == .unstaged {
                    Text("Clear filters to stage or unstage changes.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Clear line filters") { options.resetFilters() }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let stacked = typeSize.isAccessibilitySize || (scoped && (width == .compact || (isInspector && typeSize > .large)))
            let layout =
                stacked ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                if scoped {
                    Picker("Compare", selection: $model.scope) {
                        ForEach(CodeDiffScope.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                        if revisions.count > 1 { Text("Revision range").tag(nil as CodeDiffScope?) }
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize()
                }
                if !stacked { Spacer() }
                HStack(spacing: 12) {
                    if let files = model.patch?.files, !files.isEmpty {
                        Text("\(files.count) \(files.count == 1 ? "file" : "files")").foregroundStyle(.secondary)
                        if stacked { Spacer(minLength: 0) }
                        Button(
                            model.collapsed.isEmpty ? "Fold all" : "Expand all",
                            systemImage: model.collapsed.isEmpty ? "chevron.up.chevron.down" : "chevron.down"
                        ) {
                            model.collapsed = model.collapsed.isEmpty ? Set(files.map(\.id)) : []
                        }.labelStyle(.iconOnly)
                            .help(model.collapsed.isEmpty ? "Fold all files" : "Expand all files")
                        displayMenu
                    }
                }
                #if os(iOS)
                    .buttonStyle(.bordered)
                    .controlSize(isInspector ? .regular : .large)
                #endif
            }
            if model.scope == nil { rangeControls }
            if model.patch?.files.isEmpty == false { displayNotes }
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
            }
            if let patch = model.patch {
                if patch.files.isEmpty { Text("No changes in this comparison.").foregroundStyle(.secondary) }
                if patch.files.count > 8 {
                    HStack {
                        Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.secondary)
                        TextField("Filter changed paths", text: $model.filter)
                            .autocorrectionDisabled()
                            #if os(iOS)
                                .textInputAutocapitalization(.never)
                            #endif
                        if !model.filter.isEmpty {
                            Button("Clear filter", systemImage: "xmark.circle.fill") { model.filter = "" }
                                .labelStyle(.iconOnly)
                        }
                    }
                }
                let matches = patch.matching(model.filter)
                if matches.isEmpty && !model.filter.isEmpty {
                    Text("No changed paths match this filter.").foregroundStyle(.secondary)
                }
                ForEach(matches.prefix(model.visibleCount)) { file in
                    fileView(file)
                }
                if matches.count > model.visibleCount {
                    Button("Show more files (\(model.visibleCount) of \(matches.count))") { model.visibleCount += 30 }
                }
            } else if model.error == nil {
                // The patch can be prefetched in a recycled, offscreen List
                // cell long before it is visible. Keep this placeholder static.
                Label("Loading changes…", systemImage: "clock")
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.borderless)
        .disabled(model.pending)
        .onGeometryChange(for: Bool.self) { $0.size.width >= 640 } action: { wide = $0 }
        .onChange(of: options.filtersActive) { _, _ in staging = nil }
        .task(id: [model.scope?.rawValue ?? "range", model.start, model.end]) {
            await model.load(api: api, session: session, scoped: scoped, catalog: catalog)
        }
        .confirmationDialog(
            staging?.title ?? "Review staging",
            isPresented: Binding(get: { staging != nil }, set: { if !$0 { staging = nil } }),
            titleVisibility: .visible, presenting: staging
        ) { intent in
            Button(intent.verb) { Task { await stage(intent) } }
        } message: { intent in
            Text(
                verbatim: [intent.path, intent.hunk?.range, "A commit still includes the complete reviewed diff."]
                    .compactMap { $0 }.joined(separator: "\n"))
        }
    }

    @ViewBuilder private func fileView(_ file: CodePatch.File) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        layout {
            Button {
                if !model.collapsed.insert(file.id).inserted { model.collapsed.remove(file.id) }
            } label: {
                layout {
                    HStack(spacing: 6) {
                        Image(systemName: model.collapsed.contains(file.id) ? "chevron.right" : "chevron.down")
                        Text(verbatim: file.previous.map { "\($0) → \(file.path)" } ?? file.path)
                            .font(.callout.weight(.semibold))
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2).truncationMode(.middle)
                        Spacer(minLength: 2)
                    }
                    if !file.lines.isEmpty {
                        HStack {
                            Text("+\(file.additions)").foregroundStyle(.green)
                            Text("−\(file.removals)").foregroundStyle(.red)
                        }.fixedSize(horizontal: true, vertical: false)
                    }
                }.font(.caption.monospacedDigit()).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(file.path)
            .accessibilityValue(model.collapsed.contains(file.id) ? "Collapsed" : "Expanded")
            if !options.filtersActive, let scope = model.scope,
                workspace != nil && catalog.allowsEditing(session) && file.verifiedPath
                    && (model.scope == .staged || model.scope == .unstaged)
                    && catalog.actions?.contains(model.scope == .staged ? "unstage" : "stage") == true
            {
                Button(model.scope == .staged ? "Unstage" : "Stage") {
                    staging = StageIntent(scope: scope, path: file.path, hunk: nil)
                }
            }
        }
        if !model.collapsed.contains(file.id) {
            if file.lines.isEmpty {
                Label("No patch text is available for this file.", systemImage: "doc")
                    .font(.callout).foregroundStyle(.secondary)
            }
            // Keep each expanded file bounded even inside a grouped form.
            let count = model.shownLines[file.id] ?? 80
            Group {
                if wraps(file) {
                    VStack(spacing: 0) { patchLines(file, count: count) }
                } else {
                    ScrollView(.horizontal) {
                        VStack(alignment: .leading, spacing: 0) { patchLines(file, count: count) }
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.bottom, 6)
                    }
                }
            }
            .font(.system(.caption, design: .monospaced))
            .clipShape(RoundedRectangle(cornerRadius: 7))
            if file.lines.count > count {
                Button("Show more lines (\(count) of \(file.lines.count))") {
                    model.shownLines[file.id] = count + 80
                }
            }
        }
    }

    @ViewBuilder private func patchLines(_ file: CodePatch.File, count: Int) -> some View {
        if display.split && file.gutters == .both {
            HStack(spacing: 0) {
                Text("Before").frame(maxWidth: .infinity, alignment: .leading)
                Text("After").frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.caption.weight(.semibold))
            .padding(6)
            .foregroundStyle(.secondary)
        }
        ForEach(file.displayRows(options: display, limit: count)) { row in
            switch row {
            case .single(let cell):
                patchCell(cell, file: file, gutters: file.gutters, count: count)
            case .pair(let before, let after):
                HStack(alignment: .top, spacing: 0) {
                    splitCell(before, file: file, gutters: .old, count: count)
                    splitCell(after, file: file, gutters: .new, count: count)
                }
                .fixedSize(horizontal: false, vertical: true)
                .overlay { Rectangle().fill(.separator).frame(width: 1).allowsHitTesting(false) }
            }
        }
    }

    private func splitCell(
        _ cell: CodePatch.Cell?, file: CodePatch.File, gutters: CodePatch.Gutters, count: Int
    ) -> some View {
        Group {
            if let cell {
                patchCell(cell, file: file, gutters: gutters, count: count)
            } else {
                Color.clear.frame(height: 1)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(cell.map { color($0.line.kind) } ?? .secondary.opacity(0.08))
    }

    private func patchCell(
        _ cell: CodePatch.Cell, file: CodePatch.File, gutters: CodePatch.Gutters, count: Int
    ) -> some View {
        let line = cell.line
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 5))
        return layout {
            if line.kind != .header {
                if typeSize.isAccessibilitySize {
                    lineLabel(line).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                } else {
                    if gutters != .new { gutter(line.before, old: true) }
                    if gutters != .old { gutter(line.after, old: false) }
                    Text(mark(line.kind)).foregroundStyle(.secondary)
                }
            }
            sourceText(cell)
                .fixedSize(horizontal: !wraps(file), vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            if !options.filtersActive, workspace != nil, let hunk = model.hunks[line.id], hunk.lastLineIndex < count {
                let label = hunk.scope == .staged ? "Unstage hunk" : "Stage hunk"
                Button {
                    staging = StageIntent(scope: hunk.scope, path: file.path, hunk: hunk)
                } label: {
                    Text(label)
                        .font(.caption.weight(.semibold))
                        .lineLimit(2)
                        .layoutPriority(1)
                        #if os(iOS)
                            .frame(minWidth: 44, minHeight: 44)
                        #endif
                        .contentShape(Rectangle())
                }
                .layoutPriority(1)
                .accessibilityLabel("\(label) \(hunk.range) in \(file.path)")
            }
            if gutters != .old, let target = line.after, file.verifiedPath,
                catalog.allows(.comment, for: session), model.scope == .branch
            {
                Button("Comment on line \(target)", systemImage: "plus.bubble") {
                    comment(CommentAnchor(path: file.path, line: target))
                }
                .labelStyle(.iconOnly)
                .frame(minWidth: typeSize.isAccessibilitySize ? 44 : 24, minHeight: typeSize.isAccessibilitySize ? 44 : 14)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 5).padding(.vertical, 4)
        .background(display.split && file.gutters == .both && line.kind != .header ? .clear : color(line.kind))
    }

    private func wraps(_ file: CodePatch.File) -> Bool {
        wrapsLines || (display.split && file.gutters == .both)
    }

    private func sourceText(_ cell: CodePatch.Cell) -> Text {
        let text = cell.line.text
        guard let range = cell.highlight else { return Text(verbatim: text.isEmpty ? " " : text) }
        var emphasized = AttributedString(text[range])
        let tint = cell.line.kind == .addition ? Color.green : Color.red
        emphasized.backgroundColor = tint.opacity(contrast == .increased ? 0.4 : 0.26)
        return Text(AttributedString(text[..<range.lowerBound]) + emphasized + AttributedString(text[range.upperBound...]))
    }

    private func lineLabel(_ line: CodePatch.Line) -> Text {
        switch (line.before, line.after) {
        case (let old?, let new?): Text("Old \(old) · New \(new)")
        case (let old?, nil): Text("− Removed line \(old)")
        case (nil, let new?): Text("+ Added line \(new)")
        case (nil, nil): Text("")
        }
    }

    private func gutter(_ number: Int?, old: Bool) -> some View {
        Text(number.map(String.init) ?? "")
            .frame(minWidth: gutterWidth, alignment: .trailing)
            .foregroundStyle(.secondary)
            .accessibilityLabel(old ? "Old line \(number ?? 0)" : "New line \(number ?? 0)")
            .accessibilityHidden(number == nil)
    }

    private func mark(_ kind: CodePatch.Line.Kind) -> String {
        switch kind {
        case .addition: "+"
        case .deletion: "−"
        default: " "
        }
    }

    private func color(_ kind: CodePatch.Line.Kind) -> Color {
        switch kind {
        case .header: .accentColor.opacity(0.1)
        case .deletion: .red.opacity(contrast == .increased ? 0.22 : 0.13)
        case .addition: .green.opacity(contrast == .increased ? 0.22 : 0.13)
        case .context: .secondary.opacity(0.04)
        }
    }

    private func stage(_ intent: StageIntent) async {
        guard let workspace, !model.pending, !options.filtersActive, intent.scope == model.scope else { return }
        if let hunk = intent.hunk, !model.hunks.values.contains(hunk) { return }
        model.pending = true
        defer { model.pending = false }
        do {
            let result = try await workspace.setStaged(
                intent.scope == .unstaged, path: intent.path,
                in: session, capabilities: catalog, requestId: intent.requestId, hunk: intent.hunk)
            updated(result)
        } catch {
            model.error = "Staging wasn’t confirmed. Refresh before trying again."
            updated(nil)
        }
    }
}
