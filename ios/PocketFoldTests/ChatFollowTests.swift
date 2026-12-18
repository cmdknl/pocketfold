import CoreGraphics
import Testing
@testable import PocketFold

/// The chat follows its newest message only while the reader is at the bottom.
struct ChatFollowTests {
    private typealias G = ChatFollow.Geometry

    /// 2000 points of chat in a 700-point view, scrolled to its end.
    private let bottom = G(contentHeight: 2000, containerHeight: 700, offset: 1300)

    /// `#expect` can't call a mutating method itself.
    private func step(_ follow: inout ChatFollow, _ old: G, to new: G) -> Bool {
        follow.update(from: old, to: new)
    }

    @Test func aNewMessageAtTheBottomScrollsToIt() {
        var follow = ChatFollow()
        let grown = G(contentHeight: 2240, containerHeight: 700, offset: 1300)
        #expect(step(&follow, bottom, to: grown))
        #expect(follow.atBottom)
    }

    @Test func theKeyboardAtTheBottomKeepsTheNewestInView() {
        var follow = ChatFollow()
        // The keyboard takes 336 points; the offset stays, so the end is now hidden under it.
        let keyboard = G(contentHeight: 2000, containerHeight: 364, offset: 1300)
        #expect(step(&follow, bottom, to: keyboard))
        // Both at once: the keyboard is up and the reply comes in.
        let reply = G(contentHeight: 2300, containerHeight: 364, offset: 1636)
        #expect(step(&follow, G(contentHeight: 2000, containerHeight: 364, offset: 1636), to: reply))
    }

    @Test func aReaderWhoScrolledUpStaysPut() {
        var follow = ChatFollow()
        let up = G(contentHeight: 2000, containerHeight: 700, offset: 600)
        #expect(!step(&follow, bottom, to: up))
        #expect(!follow.atBottom)
        #expect(!step(&follow, up, to: G(contentHeight: 2240, containerHeight: 700, offset: 600)))
        #expect(!step(&follow, up, to: G(contentHeight: 2000, containerHeight: 364, offset: 600)))
        // Back down by hand: following again.
        #expect(!step(&follow, up, to: bottom))
        #expect(follow.atBottom)
    }

    @Test func nearTheEndCountsAsTheBottom() {
        #expect(ChatFollow.isAtBottom(G(contentHeight: 2000, containerHeight: 700, offset: 1270)))
        #expect(!ChatFollow.isAtBottom(G(contentHeight: 2000, containerHeight: 700, offset: 1200)))
        // A short chat is always at its bottom.
        #expect(ChatFollow.isAtBottom(G(contentHeight: 300, containerHeight: 700, offset: 0)))
        // The bottom inset (home indicator) is not part of what you can read.
        #expect(ChatFollow.isAtBottom(G(contentHeight: 2000, containerHeight: 700, offset: 1334, insetBottom: 34)))
    }

    @Test func alreadyShowingTheEndNeedsNoScroll() {
        var follow = ChatFollow()
        let short = G(contentHeight: 300, containerHeight: 700, offset: 0)
        #expect(!step(&follow, short, to: G(contentHeight: 400, containerHeight: 700, offset: 0)))
    }
}
