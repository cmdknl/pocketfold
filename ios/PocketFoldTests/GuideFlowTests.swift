import Testing
@testable import PocketFold

/// The guided first start's order (docs/design.md section 17).
struct GuideFlowTests {
    @Test func firstLaunchGoesWelcomeThenThreeSteps() {
        var flow = GuideFlow(addingComputer: false)
        #expect(flow.screen == .welcome && !flow.showsBack && !flow.showsStepLine && !flow.showsCancel)
        #expect(flow.showsHaveCode)
        var seen: [GuideScreen] = []
        for _ in 0..<4 {
            flow.next()
            seen.append(flow.screen)
        }
        #expect(seen == [.tailscale, .computer, .scan, .scan])  // step 3's primary is the scanner
        #expect(flow.showsStepLine && flow.showsBack && !flow.showsNotSetUp)
        for expected: GuideScreen in [.computer, .tailscale, .welcome, .welcome] {
            flow.back()
            #expect(flow.screen == expected)
        }
    }

    @Test func stepsAreNumberedAndNamed() {
        #expect(GuideScreen.steps.map { "\($0.stepNumber!) \($0.stepWord)" }
                == ["1 TAILSCALE", "2 COMPUTER", "3 SCAN"])
        #expect(GuideScreen.welcome.stepNumber == nil && GuideScreen.firstOnComputer.stepNumber == nil)
    }

    @Test func theSideScreenComesOnlyFromWelcome() {
        var flow = GuideFlow(addingComputer: false)
        flow.showFirstOnComputer()
        #expect(flow.screen == .firstOnComputer && !flow.showsStepLine && flow.showsBack && !flow.showsHaveCode)
        flow.back()
        #expect(flow.screen == .welcome)
        flow.showFirstOnComputer()
        flow.next()  // I HAVE BOTH
        #expect(flow.screen == .tailscale)
        flow.showFirstOnComputer()
        #expect(flow.screen == .tailscale)
    }

    @Test func haveACodeJumpsToStepThreeAndBackReturns() {
        var flow = GuideFlow(addingComputer: false)
        flow.haveCode()
        #expect(flow.screen == .scan && flow.showsStepLine && flow.showsBack)
        flow.back()
        #expect(flow.screen == .welcome)

        flow.next()
        flow.haveCode()  // from step 1
        flow.back()
        #expect(flow.screen == .tailscale)

        flow.next()  // step 2 has no "I have a code"
        flow.haveCode()
        #expect(flow.screen == .computer)
    }

    @Test func theStepLineGoesBackOrAhead() {
        var flow = GuideFlow(addingComputer: false)
        flow.go(to: .scan)
        #expect(flow.screen == .welcome)  // no step line on Welcome
        flow.next()
        flow.go(to: .scan)
        #expect(flow.screen == .scan)
        flow.go(to: .tailscale)
        #expect(flow.screen == .tailscale)
        flow.go(to: .welcome)
        #expect(flow.screen == .tailscale)
        // A jump by the step line forgets "I have a code": ◀ on step 3 goes to step 2.
        flow.haveCode()
        flow.go(to: .tailscale)
        flow.go(to: .scan)
        flow.back()
        #expect(flow.screen == .computer)
    }

    @Test func addingAComputerOpensStepThreeAlone() {
        var flow = GuideFlow(addingComputer: true)
        #expect(flow.screen == .scan && flow.showsCancel && flow.showsNotSetUp)
        #expect(!flow.showsStepLine && !flow.showsBack && !flow.showsHaveCode)
        flow.back()
        flow.go(to: .computer)
        #expect(flow.screen == .scan)

        flow.notSetUp()
        #expect(flow.screen == .computer && flow.showsStepLine && flow.showsBack && flow.showsCancel)
        flow.next()
        #expect(flow.screen == .scan && flow.showsStepLine && flow.showsBack && !flow.showsNotSetUp)
        flow.back()
        #expect(flow.screen == .computer)

        // ◀ on step 2 (or 1) leaves the steps: step 3 alone again.
        flow.back()
        #expect(flow.screen == .scan && !flow.showsStepLine && flow.showsNotSetUp)
        flow.notSetUp()
        flow.go(to: .tailscale)
        #expect(flow.screen == .tailscale && !flow.showsHaveCode)  // step 3 is already the way back
        flow.back()
        #expect(flow.screen == .scan && !flow.showsStepLine)
    }

    @Test func stepTwoStartsOnMacAndKeepsTheTabWhileTheGuideIsOpen() {
        #expect(ComputerTab.allCases.map(\.word) == ["MAC", "LINUX"])
        var flow = GuideFlow(addingComputer: false)
        #expect(flow.computerTab == .mac)
        flow.choose(.linux)  // only on step 2
        #expect(flow.computerTab == .mac)
        flow.next()
        flow.next()
        flow.choose(.linux)
        #expect(flow.computerTab == .linux)
        flow.back()
        flow.next()
        flow.next()
        flow.back()
        #expect(flow.screen == .computer && flow.computerTab == .linux)
        // A new guide (the next time it opens) starts on MAC again: nothing is stored.
        #expect(GuideFlow(addingComputer: true).computerTab == .mac)
    }
}

/// Welcome's POCKET NEEDS rows: a tap opens one and closes any other; a second tap closes it.
struct NeedsRowTests {
    @Test func oneRowIsOpenAtATime() {
        var open: NeedsRow?
        open = NeedsRow.toggled(open, tapping: .tailscale)
        #expect(open == .tailscale)
        open = NeedsRow.toggled(open, tapping: .program)
        #expect(open == .program)
        open = NeedsRow.toggled(open, tapping: .program)
        #expect(open == nil)
        for row in NeedsRow.allCases {
            #expect(NeedsRow.toggled(.claudeCode, tapping: row) == (row == .claudeCode ? nil : row))
        }
    }
}
