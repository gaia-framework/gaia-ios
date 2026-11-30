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
    var chat: Chat
    var isEditing: Bool
    var isSelected: Bool
    var toggleSelection: () -> Void
    
    var body: some View {
        HStack {
            if isEditing {
                Button(action: {
                    toggleSelection()
                }) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundColor(isSelected ? .blue : .gray)
                        .padding()
                }
            }
            
            if isEditing {
                rowContent
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        toggleSelection()
                    }
            } else {
                rowContent
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
            }
        }
    }

    private var rowContent: some View {
        (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(chat.title)
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    if chat.hasUnread == true {
                        Circle()
                            .fill(Color.blue)
                            .frame(width: 9, height: 9)
                    }
                }
                Text(chat.model)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
            Text(timeAgoSince(chat.activityDate ?? Date()))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    
    private func timeAgoSince(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

//#Preview {
//    ChatItem(
//        chat: Chat(
//            id: UUID().uuidString,
//            title: "Sample Chat",
//            model: "GPT-4",
//            timestamp: "2024-05-14T23:44:02.772Z",
//            instructions: "",
//            lastMessage: "hey",
//            lastMessageTime: Date()
//        ),
//        isEditing: false,
//        isSelected: false,
//        toggleSelection: {}
//    )
//}
