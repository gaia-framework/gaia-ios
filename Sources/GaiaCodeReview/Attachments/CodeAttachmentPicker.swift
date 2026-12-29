import GaiaSDK
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

public struct CodeAttachmentPicker: View {
    private let draft: CodeAttachmentDraft
    private let kinds: Set<CodeAttachment.Kind>
    private let compact: Bool
    private let beforePicking: () -> Void

    @State private var pickingFiles = false
    @State private var pickingPhotos = false
    @State private var selection: [PhotosPickerItem] = []

    public init(
        draft: CodeAttachmentDraft, kinds: Set<CodeAttachment.Kind>, compact: Bool = true,
        beforePicking: @escaping () -> Void = { /* The host can dismiss its keyboard before the system picker opens. */ }
    ) {
        self.draft = draft
        self.kinds = kinds
        self.compact = compact
        self.beforePicking = beforePicking
    }

    private var photoFilter: PHPickerFilter {
        if kinds.contains(.image) && kinds.contains(.video) { return .any(of: [.images, .videos]) }
        return kinds.contains(.video) ? .videos : .images
    }

    private var fileTypes: [UTType] {
        var types: [UTType] = []
        if kinds.contains(.image) { types.append(.image) }
        if kinds.contains(.audio) {
            types += [.mp3, .wav, .mpeg4Audio]
            types += ["ogg", "oga", "webm"].compactMap { UTType(filenameExtension: $0) }
        }
        if kinds.contains(.video) { types += [.mpeg4Movie, .quickTimeMovie] }
        return types
    }

    @ViewBuilder private var label: some View {
        if compact {
            Image(systemName: "plus")
                .font(.body.weight(.medium))
                .foregroundStyle(kinds.isEmpty ? Color.secondary : Color.accentColor)
                .frame(width: activityHitHeight, height: activityHitHeight)
                .contentShape(Rectangle())
        } else {
            Label("Attach media", systemImage: "plus.circle")
        }
    }

    private var menu: some View {
        Menu {
            if kinds.isEmpty {
                Text("Choose a model that supports media.")
            } else if draft.files.count >= CodeAttachment.maximumCount {
                Text("Remove an attachment before adding another.")
            } else {
                if kinds.contains(.image) || kinds.contains(.video) {
                    Button("Photo Library", systemImage: "photo.on.rectangle") {
                        beforePicking()
                        pickingPhotos = true
                    }
                }
                Button("Choose files…", systemImage: "folder") {
                    beforePicking()
                    pickingFiles = true
                }
                if kinds.contains(.image) {
                    Button("Paste image", systemImage: "doc.on.clipboard") {
                        if !draft.paste(kinds: kinds) { draft.report(CodeAttachmentError.invalidFile) }
                    }
                }
            }
        } label: {
            label
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        #else
        .buttonStyle(.borderless)
        #endif
        .menuIndicator(.hidden)
        .disabled(draft.importing)
        .accessibilityLabel("Attach media")
        .accessibilityHint(kinds.isEmpty ? "Choose a model that supports media." : "Browse files or photos.")
        .accessibilityIdentifier("code.attachments.add")
        .help("Attach a photo, video or audio file")
    }

    public var body: some View {
        if kinds.isEmpty {
            menu
        } else {
            menu
                .photosPicker(isPresented: $pickingPhotos, selection: $selection,
                              maxSelectionCount: max(1, CodeAttachment.maximumCount - draft.files.count),
                              selectionBehavior: .ordered, matching: photoFilter, preferredItemEncoding: .current)
                .onChange(of: selection) {
                    guard !selection.isEmpty else { return }
                    draft.choose(selection, kinds: kinds)
                    selection = []
                }
                .fileImporter(isPresented: $pickingFiles, allowedContentTypes: fileTypes,
                              allowsMultipleSelection: true) { result in
                    switch result {
                    case .success(let urls): draft.choose(urls, kinds: kinds)
                    case .failure(let error): draft.report(error)
                    }
                }
        }
    }
}

extension View {
    /// Respect normal text paste. Inspect image contents only for an explicit
    /// keyboard gesture in the active composer or the menu's Paste image action.
    public func codeImagePaste(
        _ draft: CodeAttachmentDraft?, kinds: Set<CodeAttachment.Kind>, enabled: Bool
    ) -> some View {
        onKeyPress("v", phases: .down) { key in
            guard enabled, let draft, key.modifiers == .command || key.modifiers == .control else {
                return .ignored
            }
            return draft.paste(kinds: kinds) ? .handled : .ignored
        }
        #if os(macOS)
        // AppKit can handle Command-V through the Edit menu before a text
        // editor receives key presses. Leave standard text paste to the editor.
        .onPasteCommand(of: [.image], validator: { items -> Bool? in
            guard enabled, draft != nil,
                  items.contains(where: { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) })
            else { return nil }
            return true
        }, perform: { _ in
            if let draft, !draft.paste(kinds: kinds) { draft.report(CodeAttachmentError.invalidFile) }
        })
        #endif
    }
}
