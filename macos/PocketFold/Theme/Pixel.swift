import AppKit
import SwiftUI

/// Pixel art from rows of characters; each character maps to a colour, anything else is empty.
struct PixelArt: View {
    let rows: [String]
    let colors: [Character: Color]
    var pixel: CGFloat = 3

    var body: some View {
        let width = CGFloat(rows.map(\.count).max() ?? 0) * pixel
        Canvas { context, _ in
            for (y, row) in rows.enumerated() {
                for (x, c) in row.enumerated() {
                    guard let color = colors[c] else { continue }
                    let rect = CGRect(x: CGFloat(x) * pixel, y: CGFloat(y) * pixel, width: pixel, height: pixel)
                    context.fill(Path(rect), with: .color(color))
                }
            }
        }
        .frame(width: width, height: CGFloat(rows.count) * pixel)
        .accessibilityHidden(true)
    }
}

/// The phone app's sheep, on Welcome: it walks on the spot. Holds still with Reduce Motion.
struct Sheep: View {
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static let body = [
        "....oo.oo.......",
        "...ooooooooo....",
        "..oooooooooxxx..",
        ".ooooooooooxexx.",
        ".oooooooooooxxx.",
        "..oooooooooo.x..",
        "..oooooooooo....",
        "...oo.oo.oo.....",
    ]
    nonisolated static let legs = ["....l..l..l.l...", "...l..l..l.l...."]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.45)) { context in
            let tick = reduceMotion ? 0 : Int(context.date.timeIntervalSinceReferenceDate / 0.45)
            PixelArt(
                rows: Self.body + [Self.legs[tick % 2]],
                colors: ["o": p.fg, "x": p.border, "e": p.fg, "l": p.muted], pixel: 4)
        }
        .accessibilityElement()
        .accessibilityLabel("Pocket's sheep")
    }
}

/// The phone guide's terminal drawing, beside WHAT THIS MAC NEEDS.
struct TerminalIcon: View {
    @Environment(\.palette) private var p

    var body: some View {
        PixelArt(rows: Self.terminal, colors: ["#": p.fg, "o": p.muted], pixel: 4)
    }

    static let terminal = [
        "################",
        "#oo....#.......#",
        "################",
        "#......#.......#",
        "#.o....#.o.....#",
        "#..o...#..o....#",
        "#.o....#.o.....#",
        "#...##.#...##..#",
        "#......#.......#",
        "################",
    ]
}

/// The menu bar icon: the same sheep as a template image, so macOS draws it in the menu bar's
/// own colour. The face and legs are lighter by their opacity.
enum MenuBarIcon {
    /// Two rows above the sheep and one column beside it hold the `z` and the `!`.
    static func rows(_ icon: MenuContent.Icon) -> [String] {
        let sheep = Sheep.body.map { $0 + ".." }
        let legs = Sheep.legs[0] + ".."
        let none = String(repeating: ".", count: 18)
        return switch icon {
        case .awake:
            [none, none] + sheep + [legs]
        case .asleep:
            // Eye closed, lying down, with a small z.
            ["..............oooo", "................o.", "....oo.oo......o..", "...ooooooooo..oooo"]
                + sheep.dropFirst(2).map { $0.replacingOccurrences(of: "e", with: "x") } + [none]
        case .alert:
            ["...............oo.", "...............oo.", "....oo.oo......oo.", "...ooooooooo......"]
                + ["..oooooooooxxx.oo."] + sheep.dropFirst(3) + [legs]
        }
    }

    static func image(_ icon: MenuContent.Icon, pixel: CGFloat = 1.5) -> NSImage {
        let rows = rows(icon)
        let size = NSSize(width: 18 * pixel, height: CGFloat(rows.count) * pixel)
        let image = NSImage(size: size, flipped: true) { _ in
            for (y, row) in rows.enumerated() {
                for (x, c) in row.enumerated() {
                    let opacity: CGFloat = switch c {
                    case "o", "e": 1
                    case "x": 0.5
                    case "l": 0.7
                    default: 0
                    }
                    guard opacity > 0 else { continue }
                    NSColor.black.withAlphaComponent(opacity).setFill()
                    NSRect(x: CGFloat(x) * pixel, y: CGFloat(y) * pixel, width: pixel, height: pixel).fill()
                }
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = switch icon {
        case .awake: "Pocket is on"
        case .asleep: "Pocket is off"
        case .alert: "Pocket needs you"
        }
        return image
    }
}
