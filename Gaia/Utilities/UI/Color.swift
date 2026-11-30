import SwiftUI
import UIKit

private extension UIColor {
    convenience init(hex: String) {
        var hexSanitized = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        hexSanitized = hexSanitized.replacingOccurrences(of: "#", with: "")

        var rgb: UInt64 = 0
        Scanner(string: hexSanitized).scanHexInt64(&rgb)

        let red = CGFloat((rgb >> 16) & 0xFF) / 255.0
        let green = CGFloat((rgb >> 8) & 0xFF) / 255.0
        let blue = CGFloat(rgb & 0xFF) / 255.0

        self.init(red: red, green: green, blue: blue, alpha: 1)
    }
}

extension Color {
    init(hex: String) {
        var hexSanitized = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        hexSanitized = hexSanitized.replacingOccurrences(of: "#", with: "")

        var rgb: UInt64 = 0
        Scanner(string: hexSanitized).scanHexInt64(&rgb)

        let red = Double((rgb >> 16) & 0xFF) / 255.0
        let green = Double((rgb >> 8) & 0xFF) / 255.0
        let blue = Double(rgb & 0xFF) / 255.0

        self.init(red: red, green: green, blue: blue)
    }

    private static func dynamic(light: String, dark: String) -> Color {
        Color(uiColor: UIColor { traitCollection in
            UIColor(hex: traitCollection.userInterfaceStyle == .dark ? dark : light)
        })
    }

    static let customLightBackground = Color(hex: "#F5F5F5")
    static let customDarkBackground = Color(hex: "#282828") // Soft dark gray, not pure black
    static let gaiaAccentBlue = dynamic(light: "#1764C0", dark: "#4C9FFF")
    static let gaiaAccentMint = dynamic(light: "#08785D", dark: "#4DD8B0")
    static let gaiaAccentAmber = dynamic(light: "#925500", dark: "#F6B45C")
    static let gaiaAccentIndigo = dynamic(light: "#5358C5", dark: "#7C8CFF")
    static let gaiaAccentCyan = dynamic(light: "#00759D", dark: "#56C2FF")
    static let gaiaAccentGold = dynamic(light: "#806000", dark: "#E8C26A")

    // Shared surfaces follow the system palette in both appearances. Decorative
    // cards must not introduce a separate blue-tinted theme.
    static let gaiaCanvasTop = Color(uiColor: .systemBackground)
    static let gaiaCanvasBottom = Color(uiColor: .systemBackground)
    static let gaiaSurfacePrimary = Color(uiColor: .secondarySystemGroupedBackground)
    static let gaiaSurfaceSecondary = Color(uiColor: .secondarySystemGroupedBackground)
    static let gaiaSurfaceBorder = Color(uiColor: .separator)
    static let gaiaIconPlate = Color(uiColor: .tertiarySystemFill)
    static let gaiaMutedText = Color(uiColor: .secondaryLabel)
    static let gaiaShadow = Color.black
}
