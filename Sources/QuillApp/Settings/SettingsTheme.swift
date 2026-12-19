import AppKit
import SwiftUI

enum SettingsTheme {
    static let sidebarWidth: CGFloat = 184
    static let cardRadius: CGFloat = 16
    static let innerRadius: CGFloat = 11

    static let sidebarNSColor = adaptive(light: 0xECE7E3, dark: 0x1A1715)
    static let canvasNSColor = adaptive(light: 0xF5F1EE, dark: 0x12100E)
    static let cardNSColor = adaptive(light: 0xFFFFFF, dark: 0x201C1A)
    static let wellNSColor = adaptive(light: 0xF3EEEA, dark: 0x292421)
    static let accentNSColor = adaptive(light: 0xE84F1A, dark: 0xF05B28)
    static let accentSoftNSColor = adaptive(light: 0xFCEBE4, dark: 0x3A1E14)
    static let toggleOffNSColor = adaptive(light: 0xA89B93, dark: 0x4A413C)
    static let inkNSColor = adaptive(light: 0x1B1715, dark: 0xF5F1EE)
    static let inkMutedNSColor = adaptive(light: 0x635953, dark: 0xB5A9A2)
    static let inkSubtleNSColor = adaptive(light: 0x6B615A, dark: 0xA0948C)
    static let activeRowNSColor = adaptive(light: 0xDFD8D3, dark: 0x2C2623)
    static let darkHairlineNSColor = adaptive(light: 0x000000, lightAlpha: 0.0, dark: 0xFFFFFF, darkAlpha: 0.07)
    static let borderSubtleNSColor = adaptive(light: 0x2B1E16, lightAlpha: 0.08, dark: 0xFFFFFF, darkAlpha: 0.09)
    static let shadowNSColor = adaptive(light: 0x2E1F16, lightAlpha: 0.055, dark: 0x000000, darkAlpha: 0.0)

    static var sidebarBg: Color { Color(nsColor: sidebarNSColor) }
    static var canvasBg: Color { Color(nsColor: canvasNSColor) }
    static var cardBg: Color { Color(nsColor: cardNSColor) }
    static var wellBg: Color { Color(nsColor: wellNSColor) }
    static var accent: Color { Color(nsColor: accentNSColor) }
    static var accentSoft: Color { Color(nsColor: accentSoftNSColor) }
    static var toggleOff: Color { Color(nsColor: toggleOffNSColor) }
    static var ink: Color { Color(nsColor: inkNSColor) }
    static var inkMuted: Color { Color(nsColor: inkMutedNSColor) }
    static var inkSubtle: Color { Color(nsColor: inkSubtleNSColor) }
    static var activeRow: Color { Color(nsColor: activeRowNSColor) }
    static var darkHairline: Color { Color(nsColor: darkHairlineNSColor) }
    static var borderSubtle: Color { Color(nsColor: borderSubtleNSColor) }
    static var cardShadow: Color { Color(nsColor: shadowNSColor) }

    static let emerald = Color(red: 0.086, green: 0.616, blue: 0.310)
    static let emeraldSoft = Color(red: 0.086, green: 0.616, blue: 0.310).opacity(0.14)
    static let amber = Color(red: 0.851, green: 0.467, blue: 0.024)
    static let amberSoft = Color(red: 0.851, green: 0.467, blue: 0.024).opacity(0.15)
    static let danger = Color(red: 0.863, green: 0.149, blue: 0.149)
    static let dangerSoft = Color(red: 0.863, green: 0.149, blue: 0.149).opacity(0.14)

    static let spring = Animation.spring(duration: 0.28, bounce: 0.14)

    private static func adaptive(
        light: UInt32,
        lightAlpha: CGFloat = 1.0,
        dark: UInt32,
        darkAlpha: CGFloat = 1.0
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            let hex = match == .darkAqua ? dark : light
            let alpha = match == .darkAqua ? darkAlpha : lightAlpha
            let red = CGFloat((hex >> 16) & 0xFF) / 255.0
            let green = CGFloat((hex >> 8) & 0xFF) / 255.0
            let blue = CGFloat(hex & 0xFF) / 255.0
            return NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
        }
    }
}
