import CoreGraphics

/// Whether an open chat follows its newest message. A reader at the bottom stays at the bottom
/// when a message comes in (theirs or a reply) and when the keyboard takes room; a reader who has
/// scrolled up to read stays where they are.
struct ChatFollow: Equatable {
    /// What the chat's scroll view reports, in points.
    struct Geometry: Equatable {
        var contentHeight: CGFloat
        var containerHeight: CGFloat
        var offset: CGFloat
        var insetTop: CGFloat = 0
        var insetBottom: CGFloat = 0
    }

    /// How close to the end still counts as "at the bottom".
    static let slack: CGFloat = 40

    /// A new chat opens at its newest message.
    private(set) var atBottom = true

    static func isAtBottom(_ g: Geometry) -> Bool {
        let visibleEnd = g.offset + g.containerHeight - g.insetBottom
        return visibleEnd >= g.contentHeight - slack
    }

    /// Takes a change of the scroll geometry; true when the chat should scroll to its end. The
    /// content growing or the view shrinking keeps a reader at the bottom there; only the reader's
    /// own scrolling (the sizes unchanged) decides whether they are at the bottom.
    mutating func update(from old: Geometry, to new: Geometry) -> Bool {
        let grew = new.contentHeight > old.contentHeight + 0.5
        let shrank = new.containerHeight - new.insetBottom < old.containerHeight - old.insetBottom - 0.5
        if grew || shrank {
            if atBottom { return !Self.isAtBottom(new) }
            return false
        }
        let sizesSame = abs(new.contentHeight - old.contentHeight) <= 0.5
            && abs((new.containerHeight - new.insetBottom) - (old.containerHeight - old.insetBottom)) <= 0.5
        if sizesSame { atBottom = Self.isAtBottom(new) }
        return false
    }
}
