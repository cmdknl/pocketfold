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

/// The herd: a pixel sheep that sleeps when all is quiet, walks while sessions work and jumps with
/// a red ! when one waits. Holds still with Reduce Motion.
struct Sheep: View {
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let mood: SheepMood

    private static let body = [
        "....oo.oo.......",
        "...ooooooooo....",
        "..oooooooooxxx..",
        ".ooooooooooxexx.",
        ".oooooooooooxxx.",
        "..oooooooooo.x..",
        "..oooooooooo....",
        "...oo.oo.oo.....",
    ]
    private static let legs = ["....l..l..l.l...", "...l..l..l.l...."]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.45)) { context in
            let tick = reduceMotion ? 0 : Int(context.date.timeIntervalSinceReferenceDate / 0.45)
            sprite(frame: tick % 2)
        }
        .frame(width: 64, height: 50, alignment: .bottom)
        .accessibilityElement()
        .accessibilityLabel(label)
    }

    private func sprite(frame: Int) -> some View {
        let rows: [String]
        switch mood {
        case .sleeping:
            rows = Self.body.map { $0.replacingOccurrences(of: "e", with: "x") } + ["................"]
        case .walking, .greeting:
            rows = Self.body + [Self.legs[frame]]
        case .alert, .puzzled:
            rows = Self.body + [Self.legs[0]]
        }
        let art = PixelArt(rows: rows, colors: ["o": p.fg, "x": p.border, "e": p.fg, "l": p.muted], pixel: 3)
        return art
            .offset(y: mood == .alert && frame == 1 ? -4 : 0)
            .overlay(alignment: .topTrailing) {
                switch mood {
                case .sleeping:
                    Text(frame == 0 ? "z" : "z z")
                        .font(.dot(12))
                        .foregroundStyle(p.muted)
                        .offset(x: 8, y: -16)
                case .alert:
                    Text("!")
                        .font(.dot(18))
                        .foregroundStyle(p.acc)
                        .offset(x: 4, y: frame == 1 ? -24 : -20)
                case .puzzled:
                    Text("?")
                        .font(.dot(18))
                        .foregroundStyle(p.muted)
                        .offset(x: 4, y: -20)
                case .walking, .greeting:
                    EmptyView()
                }
            }
    }

    private var label: String {
        switch mood {
        case .sleeping: "All quiet"
        case .walking: "Sessions working"
        case .alert: "A session needs you"
        case .greeting: "Pocket's sheep"
        case .puzzled: "Pocket's sheep, puzzled"
        }
    }
}

/// The guided first start's headings (docs/design.md section 17), 4 pt per pixel: `#` in the
/// text colour, `o` muted.
struct GuideIcon: View {
    @Environment(\.palette) private var p
    let rows: [String]
    var pixel: CGFloat = 4

    var body: some View {
        PixelArt(rows: rows, colors: ["#": p.fg, "o": p.muted], pixel: pixel)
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
    static let phoneAndComputer = [
        "#####.............",
        "#...#....########.",
        "#...#....#......#.",
        "#...#.o.o#......#.",
        "#...#....#......#.",
        "#.#.#....########.",
        "#####...##########",
    ]
    static let install = [
        "......##......",
        "......##......",
        "...########...",
        "....######....",
        ".....####.....",
        "......##......",
        "..............",
        "##############",
        "#............#",
        "#.oooooooo...#",
        "##############",
    ]
    static let code = [
        "#####.o..#####",
        "#...#..o.#...#",
        "#.#.#.o..#.#.#",
        "#...#..oo#...#",
        "#####.o..#####",
        "..o..o..o.o...",
        ".o.oo..o..oo.o",
        "#####.o..o.o..",
        "#...#..oo..o.o",
        "#.#.#.o..oo...",
        "#...#..o.o..o.",
        "#####.o..oo.o.",
    ]
}

/// A 7×7 icon per tool, for the chat's log rows.
struct ToolIcon: View {
    @Environment(\.palette) private var p
    let label: String

    var body: some View {
        PixelArt(rows: Self.rows(label), colors: ["#": p.muted], pixel: 2)
    }

    static func rows(_ label: String) -> [String] {
        switch label {
        case "BASH": ["#......", ".#.....", "..#....", ".#.....", "#..####", ".......", "......."]
        case "READ": ["#####..", "#...##.", "#....#.", "#.##.#.", "#....#.", "#.##.#.", "######."]
        case "EDIT", "WRITE": [".....##", "....###", "...###.", "..###..", ".###...", "##.....", "#......"]
        case "GREP", "GLOB", "SEARCH": [".###...", "#...#..", "#...#..", "#...#..", ".###...", "....##.", ".....##"]
        case "FETCH": [".#####.", "#..#..#", "#######", "#..#..#", "#######", "#..#..#", ".#####."]
        case "TODO": ["#######", "#.....#", "#....##", "##..#.#", "#.##..#", "#.....#", "#######"]
        case "AGENT": ["..###..", "..###..", "...#...", ".#####.", "...#...", "..#.#..", ".#...#."]
        case "ASK": [".####..", "#....#.", ".....#.", "...##..", "...#...", ".......", "...#..."]
        case "MCP": ["..#.#..", "..#.#..", ".#####.", ".#####.", "..###..", "...#...", "...#..."]
        case "PLAN": ["#.#####", ".......", "#.#####", ".......", "#.####.", ".......", "#.###.."]
        default: ["...#...", "..###..", ".#####.", "#######", ".#####.", "..###..", "...#..."]
        }
    }
}

/// A project's two-letter badge in its colour, with an optional status mark in the corner.
struct ProjectBadge: View {
    @Environment(\.palette) private var p
    let project: String
    var mark: String?
    var size: CGFloat = 36
    /// On a red "needs you" row: drawn in the row's ink instead of the project colour.
    var onAccent = false
    /// The mark alone in red (a waiting card that isn't filled red).
    var urgentMark = false

    var body: some View {
        let style = BadgeStyle(project: project, colorCount: p.badges.count)
        let color = onAccent ? p.onAcc : p.badgeColor(style)
        Text(style.letters)
            .font(.dot(size * 0.42))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(color, lineWidth: 2) }
            .overlay(alignment: .bottomTrailing) {
                if let mark {
                    Text(mark)
                        .font(.dot(11))
                        .foregroundStyle(urgentMark ? p.onAcc : onAccent ? p.acc : p.fg)
                        .frame(width: 16, height: 16)
                        .background(urgentMark ? p.acc : onAccent ? p.onAcc : p.bg, in: RoundedRectangle(cornerRadius: 3))
                        .overlay {
                            RoundedRectangle(cornerRadius: 3)
                                .strokeBorder(urgentMark ? p.acc : onAccent ? p.onAcc : p.border, lineWidth: 1)
                        }
                        .offset(x: 6, y: 6)
                }
            }
            .accessibilityHidden(true)
    }
}

/// The quest mark: a small pixel speech bubble with a `!` cut out, like an adventure game's
/// "this one has something for you". Drawn in the current foreground style, so it takes the
/// label's colour (red only where the label is red).
struct QuestBubble: View {
    var pixel: CGFloat = 2

    static let rows = [
        ".#######.",
        "#########",
        "####.####",
        "####.####",
        "####.####",
        "#########",
        "####.####",
        "#########",
        ".#######.",
        "..##.....",
        "..#......",
    ]

    var body: some View {
        Canvas { context, _ in
            var path = Path()
            for (y, row) in Self.rows.enumerated() {
                for (x, c) in row.enumerated() where c == "#" {
                    path.addRect(CGRect(x: CGFloat(x) * pixel, y: CGFloat(y) * pixel, width: pixel, height: pixel))
                }
            }
            context.fill(path, with: .foreground)
        }
        .frame(width: 9 * pixel, height: CGFloat(Self.rows.count) * pixel)
        .accessibilityHidden(true)
    }
}

/// QUEST on a quest box's top border, with the bubble; red when a member waits on you.
struct QuestTag: ViewModifier {
    @Environment(\.palette) private var p
    var waiting = false

    func body(content: Content) -> some View {
        content.overlay(alignment: .topLeading) {
            HStack(spacing: 5) {
                QuestBubble(pixel: 1.5)
                Text("QUEST").font(.dot(12, relativeTo: .caption))
            }
            .foregroundStyle(waiting ? p.acc : p.muted)
            .padding(.horizontal, 6)
            .background(p.bg)
            .offset(x: 10, y: -9)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Quest")
            .accessibilityAddTraits(.isHeader)
        }
    }
}
