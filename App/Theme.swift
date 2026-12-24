import SwiftUI

struct Theme: Equatable {
    var background: Color
    var surface: Color
    var text: Color
    var secondaryHex: UInt32
    var accent: Color
    var pageHex: UInt32      // behind the comic
    var isDark: Bool
    var badge: Color?        // unread counts; the accent when nil
    var progress: Color
    /// Colours of the backdrop, top left to bottom right. Empty for a flat one.
    var gradient: [Color] = []

    var secondary: Color { Color(hex: secondaryHex) }
    var page: Color { Color(hex: pageHex) }
}

enum ThemeName: String, CaseIterable, Identifiable {
    case komgaDark, komgaLight, midnight, trueBlack, press, sepia
    var id: String { rawValue }

    var label: String {
        switch self {
        case .komgaDark: return "Komga dark"
        case .komgaLight: return "Komga light"
        case .midnight: return "Midnight"
        case .trueBlack: return "True black"
        case .press: return "Press"
        case .sepia: return "Sepia"
        }
    }

    var theme: Theme {
        switch self {
        case .komgaDark:
            return Theme(background: Color(hex: 0x121212), surface: Color(hex: 0x1E1E1E), text: .white,
                         secondaryHex: 0xB0B0B0, accent: Color(hex: 0x78BAEC), pageHex: 0x121212, isDark: true,
                         progress: Color(hex: 0x78BAEC))
        case .komgaLight:
            return Theme(background: Color(hex: 0xFAFAFA), surface: .white, text: Color(hex: 0x1F1F1F),
                         secondaryHex: 0x616161, accent: Color(hex: 0x005ED3), pageHex: 0xEEEEEE, isDark: false,
                         progress: Color(hex: 0x005ED3))
        case .midnight:
            return Theme(background: Color(hex: 0x1E1E2E), surface: Color(hex: 0x28273A), text: Color(hex: 0xE3DBEE),
                         secondaryHex: 0xADA6B6, accent: Color(hex: 0xB9A8F0), pageHex: 0x17161F, isDark: true,
                         badge: Color(hex: 0xF5B58C), progress: Color(hex: 0x9BD8E8),
                         gradient: [Color(hex: 0x1E1E2E), Color(hex: 0x34202D), Color(hex: 0x27202C)])
        case .trueBlack:
            return Theme(background: .black, surface: Color(hex: 0x111111), text: Color(hex: 0xF2F2F2),
                         secondaryHex: 0x9A9A9A, accent: Color(hex: 0x78BAEC), pageHex: 0x000000, isDark: true,
                         progress: Color(hex: 0x78BAEC))
        case .press:
            return Theme(background: Color(hex: 0xF4F1EA), surface: .white, text: Color(hex: 0x1A1A1A),
                         secondaryHex: 0x5C5850, accent: Color(hex: 0xC4006A), pageHex: 0xDFDBD1, isDark: false,
                         progress: Color(hex: 0xC4006A))
        case .sepia:
            return Theme(background: Color(hex: 0xF1E5CC), surface: Color(hex: 0xF9F0DD), text: Color(hex: 0x3F3020),
                         secondaryHex: 0x6F5B42, accent: Color(hex: 0x8A4B1F), pageHex: 0xDCCBA8, isDark: false,
                         progress: Color(hex: 0x8A4B1F))
        }
    }
}

/// What sits behind every library screen.
struct Backdrop: View {
    @Environment(\.theme) private var theme

    var body: some View {
        Group {
            if theme.gradient.isEmpty {
                theme.background
            } else {
                LinearGradient(colors: theme.gradient, startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .ignoresSafeArea()
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

private struct ThemeKey: EnvironmentKey {
    static let defaultValue = ThemeName.komgaDark.theme
}

extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}
