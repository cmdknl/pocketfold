import Foundation

/// The screens of the guided first start (docs/design.md section 17).
enum GuideScreen: String, CaseIterable, Equatable, Sendable {
    /// First launch only.
    case welcome
    /// "FIRST, ON YOUR COMPUTER": Claude Code and herdr, only from Welcome's quiet link.
    case firstOnComputer
    case tailscale, computer, scan

    /// The three numbered steps, in order.
    static let steps: [GuideScreen] = [.tailscale, .computer, .scan]

    /// 1 to 3 for a step, nil for Welcome and its side screen.
    var stepNumber: Int? { Self.steps.firstIndex(of: self).map { $0 + 1 } }

    /// The step line's word: `1 TAILSCALE · 2 COMPUTER · 3 SCAN`.
    var stepWord: String {
        switch self {
        case .tailscale: "TAILSCALE"
        case .computer: "COMPUTER"
        case .scan: "SCAN"
        case .welcome, .firstOnComputer: ""
        }
    }
}

/// Step 2's tabs: Pocket for Mac, or the terminal (Linux, and a Mac without the app).
enum ComputerTab: String, CaseIterable, Equatable, Sendable {
    case mac, linux

    var word: String {
        switch self {
        case .mac: "MAC"
        case .linux: "LINUX"
        }
    }
}

/// Where the guide is, and where each button goes. Lives only as long as the setup screen:
/// nothing is stored, so it opens at Welcome again until a computer is added.
///
/// First launch: Welcome, then the three steps, with the step line and ◀. "I have a code" on
/// Welcome and step 1 jumps to step 3, and ◀ there goes back to where it came from.
/// Adding a computer (Settings ▸ Computers): step 3 alone, with CANCEL; "This computer isn't set
/// up yet" turns on the guided steps from step 2, and ◀ on steps 1 or 2 returns to step 3 alone.
/// Step 2's tab is kept while the guide is open (back and ahead), and is MAC again next time.
struct GuideFlow: Equatable, Sendable {
    private(set) var screen: GuideScreen
    /// Opened from + Add computer, over the app.
    let addingComputer: Bool
    /// Going through the steps: the step line shows, and step 3 has ◀.
    private(set) var guided: Bool
    /// Step 2's tab: MAC first.
    private(set) var computerTab: ComputerTab = .mac
    /// The screen "I have a code" left, for ◀ on step 3.
    private var jumpedFrom: GuideScreen?

    init(addingComputer: Bool) {
        self.addingComputer = addingComputer
        screen = addingComputer ? .scan : .welcome
        guided = !addingComputer
    }

    var showsStepLine: Bool { guided && screen.stepNumber != nil }
    var showsBack: Bool { screen != .welcome && (screen != .scan || guided) }
    var showsCancel: Bool { addingComputer }
    /// "I have a code ▸ scan".
    var showsHaveCode: Bool { !addingComputer && (screen == .welcome || screen == .tailscale) }
    /// "This computer isn't set up yet ▸": Add computer only.
    var showsNotSetUp: Bool { addingComputer && screen == .scan && !guided }

    /// The primary button: START, I HAVE BOTH, IT'S ON, I SEE THE CODE. Step 3's primary is
    /// the scanner, which doesn't move the guide.
    mutating func next() {
        switch screen {
        case .welcome, .firstOnComputer: move(to: .tailscale)
        case .tailscale: move(to: .computer)
        case .computer: move(to: .scan)
        case .scan: break
        }
    }

    /// A tap on step 2's MAC or LINUX.
    mutating func choose(_ tab: ComputerTab) {
        guard screen == .computer else { return }
        computerTab = tab
    }

    mutating func back() {
        switch screen {
        case .welcome: break
        case .firstOnComputer: move(to: .welcome)
        case .tailscale where addingComputer, .computer where addingComputer:
            guided = false
            move(to: .scan)
        case .tailscale: move(to: .welcome)
        case .computer: move(to: .tailscale)
        case .scan:
            guard guided else { return }
            move(to: jumpedFrom ?? .computer)
        }
    }

    /// Welcome's "Don't have herdr or Claude Code yet? ▸".
    mutating func showFirstOnComputer() {
        guard screen == .welcome else { return }
        move(to: .firstOnComputer)
    }

    /// "I have a code ▸ scan".
    mutating func haveCode() {
        guard showsHaveCode else { return }
        let from = screen
        move(to: .scan)
        jumpedFrom = from
    }

    /// "This computer isn't set up yet ▸".
    mutating func notSetUp() {
        guard showsNotSetUp else { return }
        guided = true
        move(to: .computer)
    }

    /// A tap on the step line, back or ahead.
    mutating func go(to step: GuideScreen) {
        guard showsStepLine, step.stepNumber != nil else { return }
        move(to: step)
    }

    #if DEBUG
    /// For simulator screenshots (`-guideStep`, `-guideTab`): straight to a screen, as if
    /// walked there.
    mutating func open(_ screen: GuideScreen, tab: ComputerTab? = nil) {
        guided = !addingComputer || screen != .scan
        move(to: screen)
        if let tab { computerTab = tab }
    }
    #endif

    private mutating func move(to screen: GuideScreen) {
        self.screen = screen
        jumpedFrom = nil
    }
}

/// Welcome's POCKET NEEDS rows. Each opens to a short explanation; one is open at a time.
enum NeedsRow: String, CaseIterable, Equatable, Sendable {
    case claudeCode, tailscale, program

    /// A tap on `row`: opens it (closing any other), or closes it when it is the open one.
    static func toggled(_ open: NeedsRow?, tapping row: NeedsRow) -> NeedsRow? {
        open == row ? nil : row
    }
}
