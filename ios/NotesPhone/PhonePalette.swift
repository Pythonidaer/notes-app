import SwiftUI
import UIKit

enum PhonePalette {
    static let lightAccent = "#A22662"
    static let darkAccent = "#F28CBA"

    static let accent = adaptive(light: lightAccent, dark: darkAccent)
    static let confirmation = Color(red: 162 / 255, green: 38 / 255, blue: 98 / 255)
    static let canvas = adaptive(light: "#F7F5F6", dark: "#000000")
    static let surface = adaptive(light: "#FFFFFF", dark: "#1C1C1E")
    static let field = adaptive(light: "#EFECF0", dark: "#2B2B2E")
    static let editorCanvas = adaptive(light: "#FFFCFE", dark: "#000000")
    static let ink = adaptive(light: "#221F22", dark: "#F8F7F8")
    static let secondaryInk = adaptive(light: "#666167", dark: "#ADABB1")
    static let chevron = adaptive(light: "#757078", dark: "#838189")
    static let divider = adaptive(light: "#E4E0E4", dark: "#39393D")
    static let accentSurface = adaptive(light: "#F9E5EF", dark: "#412739")

    private static func adaptive(light: String, dark: String) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            let rgb = UInt32(hex.dropFirst(), radix: 16) ?? 0
            return UIColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
}

extension View {
    @ViewBuilder
    func phoneGlass<S: Shape>(in shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            background {
                if let tint {
                    shape.fill(tint)
                } else {
                    shape.fill(.regularMaterial)
                }
            }
        }
    }
}
