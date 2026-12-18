import CoreText
import SwiftUI

/// The phone app's colour tokens (docs/design.md section 2, ios/PocketFold/Theme/Theme.swift):
/// Grey brick, dark. The phone's red isn't here: it means "a session needs you", and nothing in
/// this app is that.
struct Palette: Equatable, Sendable {
    var bg = Color(hex: 0x141517)
    var panel = Color(hex: 0x1F2023)
    var border = Color(hex: 0x6E7076)
    var fg = Color(hex: 0xE4E2D8)
    var muted = Color(hex: 0xA5A49C)
    var rule = Color(hex: 0x33353A)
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
    @Entry var palette = Palette()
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
