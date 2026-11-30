//
//  ShortcutButton.swift
//  Gaia
//
//  Created by GAIA Framework on 5/20/24.
//

import SwiftUI

struct ShortcutButton: View {
    let title: String
    let subtitle: String?
    let color: Color
    let icon: String

    init(title: String, subtitle: String? = nil, color: Color, icon: String) {
        self.title = title
        self.subtitle = subtitle
        self.color = color
        self.icon = icon
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                Image(systemName: icon)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(color)
                    .frame(width: 44, height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.gaiaIconPlate)
                    )

                Spacer(minLength: 0)

                Image(systemName: "arrow.up.right")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(color.opacity(0.85))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)

                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(Color.gaiaMutedText)
                        .lineLimit(2)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 138, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.gaiaSurfacePrimary, Color.gaiaSurfaceSecondary],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.gaiaSurfaceBorder.opacity(0.9), lineWidth: 1)
        )
        .shadow(color: Color.gaiaShadow.opacity(0.12), radius: 14, x: 0, y: 10)
    }
}

#Preview {
    ShortcutButton(title: "Test", subtitle: "Quick access", color: Color(.systemGray5), icon: "gear")
}
