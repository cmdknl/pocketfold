import Foundation
import Testing
@testable import PocketFold

/// Pasting into a message field (Views/MessageField.swift).
@Suite struct PastePlanTests {
    @Test func imageOnlyAttaches() {
        let plan = PastePlan(images: 1, hasText: false, slots: 5)
        #expect(plan == PastePlan(images: 1, hasText: false, slots: 1))
        #expect(plan.images == 1 && !plan.text && plan.offersPaste)
    }

    @Test func textOnlyPastesText() {
        let plan = PastePlan(images: 0, hasText: true, slots: 5)
        #expect(plan.images == 0 && plan.text && plan.offersPaste)
    }

    @Test func bothDoesBoth() {
        let plan = PastePlan(images: 1, hasText: true, slots: 5)
        #expect(plan.images == 1 && plan.text)
    }

    @Test func onlyWhatStillFits() {
        #expect(PastePlan(images: 4, hasText: false, slots: 2).images == 2)
    }

    @Test func fullOffersNoPasteForAnImage() {
        let plan = PastePlan(images: 1, hasText: false, slots: 0)
        #expect(plan.images == 0 && !plan.offersPaste)
        // Full, with text too: the text still pastes.
        #expect(PastePlan(images: 1, hasText: true, slots: 0) == PastePlan(images: 0, hasText: true, slots: 0))
    }

    @Test func emptyClipboardOffersNothing() {
        #expect(!PastePlan(images: 0, hasText: false, slots: 5).offersPaste)
    }
}
