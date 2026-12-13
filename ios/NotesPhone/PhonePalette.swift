import SwiftUI
import UIKit

enum PhonePalette {
    static let lightAccent = "#A22662"
    static let darkAccent = "#F28CBA"

    static let accent = adaptive(light: lightAccent, dark: darkAccent)
    static let confirmation = Color(red: 162 / 255, green: 38 / 255, blue: 98 / 255)
    static let canvas = adaptive(light: "#F9F4F6", dark: "#19151A")
    static let surface = adaptive(light: "#FFFDFE", dark: "#261F27")
    static let ink = adaptive(light: "#241C23", dark: "#F1EAF0")
    static let secondaryInk = adaptive(light: "#6B5B67", dark: "#B8A8B5")
    static let divider = adaptive(light: "#E9DEE5", dark: "#392F39")
    static let accentSurface = adaptive(light: "#F9E5EF", dark: "#412739")
    static let onAccent = adaptive(light: "#FFFFFF", dark: "#301325")

    private static func adaptive(light: String, dark: String) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            let rgb = UInt32(hex.dropFirst(), radix: 16) ?? 0
            return UIColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
}
