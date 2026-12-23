//
//  ChatItem.swift
//  Gaia
//
//  Created by GAIA Framework on 5/27/24.
//

import GaiaSDK
import SwiftUI

struct ChatItem: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let chat: Chat
    let title: String

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(verbatim: title)
                        .font(.headline)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                    if chat.hasUnread == true {
                        Circle()
                            .fill(.tint)
                            .frame(width: 9, height: 9)
                            .accessibilityLabel("Unread")
                    }
                }
                Group {
                    if chat.fresh == true {
                        Label("Fresh chat", systemImage: "bubble.left.and.bubble.right")
                    }
                    if chat.projectId != nil {
                        Label("Project chat", systemImage: "folder")
                    }
                    if chat.assistantId != nil {
                        Label("Assistant chat", systemImage: "person.crop.circle")
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                if !chat.model.isEmpty {
                    Text(verbatim: chat.model)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                        .truncationMode(.middle)
                }
            }
            if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
            if let activity = chat.activityDate {
                Text(activity, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityValue(chat.isPinned ? Text("Pinned") : Text(""))
    }
}
