import Foundation

/// A project's badge: two letters and one of the theme's badge colours, both derived from the
/// project name, so new projects get one without any setup and keep it (docs/design.md, section 11).
struct BadgeStyle: Equatable, Sendable {
    let letters: String
    /// Index into `Palette.badges`.
    let colorIndex: Int

    init(project: String, colorCount: Int = 8) {
        letters = Self.letters(project)
        colorIndex = colorCount > 0 ? Int(Self.fnv1a(project.lowercased()) % UInt32(colorCount)) : 0
    }

    /// First letters of the first two words (`photo-reel` → PR, `EventShop-api` → ES), or
    /// the first two letters of a single word (`Chores` → CH). Words split on `-`, `_`, `.`, spaces and
    /// a capital after a lowercase letter.
    static func letters(_ name: String) -> String {
        var words: [String] = []
        var current = ""
        var previous: Character?
        for c in name {
            if !(c.isLetter || c.isNumber) {
                if !current.isEmpty { words.append(current) }
                current = ""
            } else if c.isUppercase, let previous, previous.isLowercase, !current.isEmpty {
                words.append(current)
                current = String(c)
            } else {
                current.append(c)
            }
            previous = c
        }
        if !current.isEmpty { words.append(current) }

        let picked: String
        switch words.count {
        case 0: return "?"
        case 1: picked = String(words[0].prefix(2))
        default: picked = String(words[0].prefix(1)) + String(words[1].prefix(1))
        }
        return picked.uppercased()
    }

    /// Stable across launches and devices, unlike `hashValue`.
    static func fnv1a(_ s: String) -> UInt32 {
        var hash: UInt32 = 0x811C9DC5
        for byte in s.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        return hash
    }
}

extension HomeSections {
    /// The mode most sessions are in. Rows only tag sessions in a different mode, so a list where
    /// everything runs in auto doesn't repeat `auto` on every row. Ties prefer the stricter mode.
    static func usualMode(_ agents: [Agent]) -> PermissionMode? {
        let order: [PermissionMode] = [.manual, .plan, .acceptEdits, .auto]
        let counts = Dictionary(grouping: agents.compactMap(\.permissionMode).filter { $0 != .unknown }) { $0 }
            .mapValues(\.count)
        guard let top = counts.values.max() else { return nil }
        return order.first { counts[$0] == top }
    }
}

/// What the home screen's sheep is doing.
enum SheepMood: Equatable, Sendable {
    case sleeping, walking, alert
    /// The guide's Welcome: walking, with nothing to report.
    case greeting
    /// "It doesn't connect": standing still with a muted ? over its head.
    case puzzled

    init(waiting: Int, working: Int) {
        self = waiting > 0 ? .alert : working > 0 ? .walking : .sleeping
    }
}
