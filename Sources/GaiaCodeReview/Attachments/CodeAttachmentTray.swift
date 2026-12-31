import GaiaSDK
import SwiftUI

/// One shelf for a new session, a follow-up and the expanded editor.
public struct CodeAttachmentTray: View {
    @ScaledMetric(relativeTo: .caption) private var labelHeight: CGFloat = 44
    private let draft: CodeAttachmentDraft
    private let kinds: Set<CodeAttachment.Kind>
    private let queued: Bool
    private let locked: Bool

    public init(
        draft: CodeAttachmentDraft, kinds: Set<CodeAttachment.Kind>, queued: Bool = false, locked: Bool = false
    ) {
        self.draft = draft
        self.kinds = kinds
        self.queued = queued
        self.locked = locked
    }

    public var body: some View {
        if draft.occupied || draft.error != nil {
            VStack(alignment: .leading, spacing: 6) {
                if !draft.files.isEmpty {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 8) {
                                ForEach(draft.files) { file in
                                    CodeAttachmentTile(item: file.metadata, local: file, remove: {
                                        draft.remove(file)
                                    })
                                }
                            }
                        }
                        .onChange(of: draft.ids) { previous, current in
                            if let newest = current.last, current.count > previous.count {
                                proxy.scrollTo(newest, anchor: .trailing)
                            }
                        }
                    }
                    .frame(height: max(68, labelHeight))
                    .disabled(draft.importing || locked)
                    .privacySensitive()
                }
                if draft.importing {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Preparing media…")
                        Spacer()
                        Button("Cancel") { draft.cancelImport() }
                            .frame(minHeight: activityHitHeight)
                    }
                } else if let message = draft.error {
                    HStack(spacing: 8) {
                        warning(message)
                        Spacer(minLength: 0)
                        Button("Dismiss") { draft.dismissError() }
                            .frame(minHeight: activityHitHeight)
                    }
                } else if !draft.ready(for: kinds) {
                    warning(CodeAttachmentError.unsupportedModel.localizedDescription)
                } else if queued {
                    Label("Attachments go with the queued follow-up.", systemImage: "clock")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.callout)
            .buttonStyle(.borderless)
            .accessibilityIdentifier("code.attachments.draft")
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("code.attachments.warning")
    }
}

public struct SavedCodeAttachments: View {
    @ScaledMetric(relativeTo: .caption) private var labelHeight: CGFloat = 44
    private let items: [CodeAttachment]
    private let api: CodeSessionsClient
    private let sessionID: String
    private let alignment: UnitPoint
    private let isCurrent: () -> Bool

    public init(_ items: [CodeAttachment], api: CodeSessionsClient, sessionID: String,
                alignment: UnitPoint = .trailing, isCurrent: @escaping () -> Bool = { true }) {
        self.items = items
        self.api = api
        self.sessionID = sessionID
        self.alignment = alignment
        self.isCurrent = isCurrent
    }

    public var body: some View {
        if !items.isEmpty {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(items.indices, id: \.self) { index in
                        let item = items[index]
                        CodeAttachmentTile(item: item, load: {
                            guard isCurrent() else { throw CancellationError() }
                            let file = try await api.attachment(item, sessionID: sessionID)
                            guard isCurrent() else { throw CancellationError() }
                            return file
                        })
                        .id([sessionID, item.id])
                    }
                }
            }
            .defaultScrollAnchor(alignment)
            .frame(height: max(68, labelHeight))
            .privacySensitive()
            .accessibilityIdentifier("code.attachments.saved")
        }
    }
}
