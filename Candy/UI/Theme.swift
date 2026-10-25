import SwiftUI
import UIKit
import CoreText

/// Candy brand colours. Lemon is a fill colour: never use it for text on light surfaces.
enum Candy {
    static let lemon = Color(hex: 0xFFC83D)
    static let lemonLight = Color(hex: 0xFFE07A)
    static let lemonDeep = Color(hex: 0xF2A81D)
    static let raspberry = Color(hex: 0xC2185B)
    static let pink = Color(hex: 0xFF8FB4)
    static let grape = Color(hex: 0x6C47E8)
    static let mint = Color(hex: 0x12A37A)
    static let plum = Color(hex: 0x1D1724)
    static let cream = Color(hex: 0xFBF8F6)
    static let callBackground = Color(hex: 0x14101A)
    static let callMuted = Color(hex: 0xA79EAD)
    static let endCall = Color(hex: 0xE5484D)
}

/// Light/dark roles, matching the Android app's Material colour scheme.
enum Palette {
    static let primary = Color.dynamic(0xC2185B, 0xFF8FB4)
    static let onPrimary = Color.dynamic(0xFFFFFF, 0x4A0A24)
    static let primaryContainer = Color.dynamic(0xF7E1E9, 0x4A1A33)
    static let onPrimaryContainer = Color.dynamic(0x1D1724, 0xFFD9E5)
    static let secondaryContainer = Color.dynamic(0xEEE8FF, 0x2F2552)
    static let onSecondaryContainer = Color.dynamic(0x2A1A73, 0xE5DDFF)
    static let tertiary = Color.dynamic(0x0E7A5C, 0x3DD6A0)
    static let background = Color.dynamic(0xFBF8F6, 0x14101A)
    static let onBackground = Color.dynamic(0x1D1724, 0xF4EFF7)
    static let surfaceVariant = Color.dynamic(0xF1ECEF, 0x2A2233)
    static let onSurfaceVariant = Color.dynamic(0x6B6271, 0xA79EAD)
    static let containerLowest = Color.dynamic(0xFFFFFF, 0x0F0C14)
    static let container = Color.dynamic(0xF7F2F4, 0x201A28)
    static let containerHigh = Color.dynamic(0xF1ECEF, 0x271F30)
    static let containerHighest = Color.dynamic(0xEBE4E8, 0x2E2638)
    static let outline = Color.dynamic(0xD3C9CF, 0x4A3F55)
    static let outlineVariant = Color.dynamic(0xEEE7EA, 0x2E2638)
    static let error = Color.dynamic(0xB42318, 0xFF8A80)
    static let errorContainer = Color.dynamic(0xFEE4E2, 0x3D1612)
    static let onErrorContainer = Color.dynamic(0x7A271A, 0xFFDAD5)
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: alpha)
    }
}

extension Color {
    init(hex: UInt32) { self.init(uiColor: UIColor(hex: hex)) }

    static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}

/// Plus Jakarta Sans for UI, JetBrains Mono for code. Both are bundled variable
/// fonts; the weight is set on the `wght` axis and sizes follow Dynamic Type.
enum CandyFont {
    static let display = sans(28, 800, .largeTitle)
    static let headline = sans(24, 800, .title1)
    static let title = sans(20, 700, .title2)
    static let titleSmall = sans(16, 700, .headline)
    static let body = sans(16, 400, .body)
    static let bodyMedium = sans(14, 400, .subheadline)
    static let bodySmall = sans(12.5, 400, .footnote)
    static let label = sans(14, 600, .subheadline)
    static let labelSmall = sans(11.5, 600, .caption1)
    static let code = mono(12.5, 400, .footnote)

    static func sans(_ size: CGFloat, _ weight: CGFloat, _ style: UIFont.TextStyle = .body) -> Font {
        make("PlusJakartaSans-Regular", size, weight, style, fallback: .systemFont(ofSize: size, weight: uiWeight(weight)))
    }

    static func mono(_ size: CGFloat, _ weight: CGFloat = 400, _ style: UIFont.TextStyle = .body) -> Font {
        make("JetBrainsMono-Regular", size, weight, style, fallback: .monospacedSystemFont(ofSize: size, weight: uiWeight(weight)))
    }

    static func uiSans(_ size: CGFloat, _ weight: CGFloat = 400) -> UIFont {
        uiFont("PlusJakartaSans-Regular", size, weight) ?? .systemFont(ofSize: size, weight: uiWeight(weight))
    }

    private static func make(_ name: String, _ size: CGFloat, _ weight: CGFloat, _ style: UIFont.TextStyle, fallback: UIFont) -> Font {
        let base = uiFont(name, size, weight) ?? fallback
        return Font(UIFontMetrics(forTextStyle: style).scaledFont(for: base) as CTFont)
    }

    private static func uiFont(_ name: String, _ size: CGFloat, _ weight: CGFloat) -> UIFont? {
        guard UIFont(name: name, size: size) != nil else { return nil }
        let wght = NSNumber(value: 0x7767_6874) // 'wght'
        let attributes: [UIFontDescriptor.AttributeName: Any] = [
            .name: name,
            UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [wght: weight],
        ]
        return UIFont(descriptor: UIFontDescriptor(fontAttributes: attributes), size: size)
    }

    private static func uiWeight(_ w: CGFloat) -> UIFont.Weight {
        switch w {
        case ..<450: return .regular
        case ..<550: return .medium
        case ..<650: return .semibold
        case ..<750: return .bold
        default: return .heavy
        }
    }
}
