import GaiaSDK
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Mounted only while an individual operation is expanded. Never substitute the current workspace diff.
struct CodeToolDetail: View {
    let entry: CodeSession.Activity.Entry
    let load: CodeDetailLoader
    let reveal: () -> Void
    @State private var content: Content?
    @State private var failed = false
    @State private var retry = 0

    private struct Content: Sendable {
        let detail: CodeSession.Activity.Detail
        let files: [CodePatch.File]

        static func prepare(_ detail: CodeSession.Activity.Detail) async -> Content {
            Content(detail: detail, files: detail.files)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let content {
                if let patch = content.detail.patch, !patch.isEmpty {
                    HStack {
                        Text("Changes from this edit").font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        CodeCopyButton(text: patch, title: "Copy patch")
                    }
                    if content.files.isEmpty {
                        Text(verbatim: patch).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                ForEach(content.files) { file in
                    OperationPatch(file: file, showName: content.files.count > 1)
                }
                if let output = content.detail.output, !output.isEmpty {
                    CommandOutput(output: output)
                } else if content.detail.patch?.isEmpty != false {
                    Text("No output was recorded.").foregroundStyle(.secondary)
                }
                if content.detail.truncated {
                    Label("Only part of this result was captured.", systemImage: "ellipsis.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if failed {
                HStack {
                    Text("Couldn’t load this update.").foregroundStyle(.secondary)
                    Button("Retry") { retry += 1 }.foregroundStyle(.tint)
                }
            } else {
                ProgressView("Loading…").controlSize(.small)
            }
        }
        .privacySensitive()
        .onChange(of: content != nil || failed) {
            if content != nil || failed { reveal() }
        }
        .task(id: retry) {
            guard content == nil else { return }
            failed = false
            do {
                let detail = try await load(entry)
                try Task.checkCancellation()
                let ready = await Content.prepare(detail)
                try Task.checkCancellation()
                content = ready
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

private struct OperationPatch: View {
    let file: CodePatch.File
    let showName: Bool
    @State private var limit = 40

    var body: some View {
        if showName {
            Text(verbatim: file.path).font(.caption.weight(.medium))
        }
        VStack(spacing: 0) {
            ForEach(file.displayRows(options: .init(), limit: limit)) { row in
                if case .single(let cell) = row {
                    CodePatchCell(cell: cell, gutters: file.gutters, numberDigits: file.numberDigits) {
                        EmptyView()
                    }
                }
            }
        }
        .font(.caption.monospaced())
        .clipShape(RoundedRectangle(cornerRadius: 8))
        if file.lines.count > limit {
            Button("Show more lines (\(limit) of \(file.lines.count))") { limit += 40 }
                .foregroundStyle(.tint)
        }
    }
}

private struct CommandOutput: View {
    let output: String
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Output").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                CodeCopyButton(text: output, title: "Copy output")
            }
            Text(verbatim: expanded ? output : String(output.prefix(2400)))
                .font(.caption.monospaced())
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if output.dropFirst(2400).isEmpty == false {
                Button(expanded ? "Show less" : "Show all output") { expanded.toggle() }
                    .foregroundStyle(.tint)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.bottom, 10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct CodeCopyButton: View {
    let text: String
    let title: String
    @State private var copied = false

    var body: some View {
        Button {
            #if os(macOS)
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(text, forType: .string)
            #else
            UIPasteboard.general.string = text
            copied = true
            #endif
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .frame(minWidth: activityHitHeight, minHeight: activityHitHeight)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(copied ? "Copied" : title)
        .help(title)
        .foregroundStyle(.secondary)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
    }
}
