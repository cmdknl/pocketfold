import CoreText
import SwiftUI

/// The colour tokens every screen is built from (docs/design.md, section 2).
/// `acc` means one thing only: a session needs you.
struct Palette: Equatable, Sendable {
    let bg, panel, border, fg, muted, rule, hi, sel, acc, onAcc, accMuted: Color
    /// Eight project badge colours, none close to `acc`.
    var badges: [Color] = []
}

enum ThemeChoice: String, CaseIterable, Identifiable, Sendable {
    case greyBrick, olive, amber, catppuccin

    var id: String { rawValue }

    var name: String {
        switch self {
        case .greyBrick: "Grey brick"
        case .olive: "Olive LCD"
        case .amber: "Amber backlight"
        case .catppuccin: "Catppuccin Mocha"
        }
    }

    /// Option themes are dark only and override the system appearance.
    var forcedScheme: ColorScheme? { self == .greyBrick ? nil : .dark }

    func palette(_ scheme: ColorScheme) -> Palette {
        switch self {
        case .greyBrick where scheme == .light:
            Palette(hex: 0xE9E7E0, 0xF5F4EF, 0x7C7E83, 0x1C1D20, 0x55565B, 0xCFCDC6, 0x000000, 0xE0DED6, 0xC8352A, 0xFFFFFF, 0xFFE1DC,
                    badges: [0x4F7A2A, 0xA06A00, 0x1F7F7F, 0x2F64A8, 0x6A4FB0, 0x8A6420, 0x2E8A57, 0x5A6170])
        case .greyBrick:
            Palette(hex: 0x141517, 0x1F2023, 0x6E7076, 0xE4E2D8, 0xA5A49C, 0x33353A, 0xFFFFFF, 0x2B2D31, 0xF2584A, 0x160806, 0x4A1712,
                    badges: [0x8FB06A, 0xF0B44C, 0x5FB3B3, 0x7AA7E0, 0xA58BD6, 0xC9A25E, 0x7FCFA0, 0xB0B7C3])
        case .olive:
            Palette(hex: 0x0D1A0F, 0x142817, 0x5E8A34, 0xCFE3A0, 0x8FB06A, 0x2F4F24, 0xE6F2C4, 0x1E3A1F, 0xF0B44C, 0x1A1205, 0x4A3510,
                    badges: [0x9FD3C7, 0x7FB2E0, 0xC3A6E8, 0xB8D86B, 0xD9C7A0, 0x6FC28F, 0xA8B5FF, 0xE0E0C0])
        case .amber:
            Palette(hex: 0x110C06, 0x1C150B, 0x8C6A2B, 0xFFD58A, 0xC9A25E, 0x3A2C15, 0xFFE9BF, 0x2A1F0F, 0xFF6F4D, 0x1A0703, 0x5A1D0E,
                    badges: [0x9FD3C7, 0x7FB2E0, 0xC3A6E8, 0xB8D86B, 0x6FC28F, 0xA8B5FF, 0xE8D27A, 0xD0D0D0])
        case .catppuccin:
            Palette(hex: 0x181825, 0x1E1E2E, 0x6C7086, 0xCDD6F4, 0xA6ADC8, 0x313244, 0x89DCEB, 0x313244, 0xF38BA8, 0x11111B, 0x5A2638,
                    badges: [0xA6E3A1, 0xF9E2AF, 0xFAB387, 0x94E2D5, 0x89DCEB, 0x89B4FA, 0xB4BEFE, 0xCBA6F7])
        }
    }
}

extension Palette {
    init(hex bg: UInt32, _ panel: UInt32, _ border: UInt32, _ fg: UInt32, _ muted: UInt32, _ rule: UInt32,
         _ hi: UInt32, _ sel: UInt32, _ acc: UInt32, _ onAcc: UInt32, _ accMuted: UInt32, badges: [UInt32]) {
        self.init(
            bg: Color(hex: bg), panel: Color(hex: panel), border: Color(hex: border), fg: Color(hex: fg),
            muted: Color(hex: muted), rule: Color(hex: rule), hi: Color(hex: hi), sel: Color(hex: sel),
            acc: Color(hex: acc), onAcc: Color(hex: onAcc), accMuted: Color(hex: accMuted),
            badges: badges.map { Color(hex: $0) })
    }

    func badgeColor(_ style: BadgeStyle) -> Color {
        badges.isEmpty ? muted : badges[style.colorIndex % badges.count]
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255)
    }
}

extension EnvironmentValues {
    @Entry var palette = ThemeChoice.greyBrick.palette(.dark)
}

// MARK: - Fonts

enum Fonts {
    static let files = ["DotGothic16-Regular", "JetBrainsMono-Regular", "JetBrainsMono-SemiBold"]

    /// Registers the bundled fonts for this process. Nothing is loaded from the network.
    static func register() {
        for name in files {
            let url = Bundle.main.url(forResource: name, withExtension: "ttf")
                ?? Bundle.main.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts")
            if let url {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }
}

extension Font {
    /// The dot-matrix display face.
    static func dot(_ size: CGFloat, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom("DotGothic16-Regular", size: size, relativeTo: style)
    }

    /// Code, paths and project names.
    static func mono(_ size: CGFloat, semibold: Bool = false, relativeTo style: Font.TextStyle = .callout) -> Font {
        .custom(semibold ? "JetBrainsMono-SemiBold" : "JetBrainsMono-Regular", size: size, relativeTo: style)
    }
}
