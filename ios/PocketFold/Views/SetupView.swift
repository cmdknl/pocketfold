import SwiftUI

/// The guided first start (docs/design.md section 17): on first launch Welcome and three steps,
/// TAILSCALE · COMPUTER · SCAN; from Settings ▸ Computers ▸ + Add computer, step 3 alone
/// with CANCEL. Only a host that answers is added, next to the others. The guide remembers
/// nothing: it opens at Welcome again until a computer is added.
struct SetupView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p
    @State private var flow: GuideFlow
    @State private var host = ""
    @State private var checking = false
    @State private var failure: ConnectFailure?
    /// The host CONNECT last tried, for TRY AGAIN.
    @State private var tried: ServerConfig?
    /// What COPY last put on the pasteboard, while its button says COPIED.
    @State private var copied: String?
    /// The POCKET NEEDS row that is open on Welcome, if any.
    @State private var openNeed: NeedsRow?
    /// The screen goes on below what shows: "▼ scroll for more" over its bottom edge.
    @State private var moreBelow = false
    /// The screen is longer than the space it has: the hint's strip is there (see `hintStrip`).
    @State private var overflows = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(addingComputer: Bool) {
        _flow = State(initialValue: GuideFlow(addingComputer: addingComputer))
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollViewReader { proxy in
                ScrollView {
                    content
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 18)
                        .padding(.top, 12)
                        .padding(.bottom, 20)
                    #if DEBUG
                    Color.clear.frame(height: 1).id(Self.endID)
                    #endif
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
                .onScrollGeometryChange(for: [Bool].self) { g in
                    [g.visibleRect.maxY < g.contentSize.height - 8, g.contentSize.height > g.containerSize.height + 1]
                } action: { _, now in
                    overflows = now[1]
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { moreBelow = now[0] }
                }
                // An opened row on a short screen: scroll just enough to show its explanation.
                .onChange(of: openNeed) { _, row in
                    guard let row else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { proxy.scrollTo(row, anchor: nil) }
                }
                #if DEBUG
                // `-guideScrollEnd YES`: the end of a long screen, for screenshots.
                .task {
                    guard UserDefaults.standard.bool(forKey: "guideScrollEnd") else { return }
                    try? await Task.sleep(for: .milliseconds(600))
                    proxy.scrollTo(Self.endID, anchor: .bottom)
                }
                #endif
            }
            hintStrip
            bottom
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 16)
        }
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .foregroundStyle(p.fg)
        #if DEBUG
        .task { debugLaunch() }
        #endif
    }

    // MARK: - Frame

    /// "▼ scroll for more" in its own strip between the screen and the bottom row, so it never
    /// covers anything. The strip is there only on a screen longer than the phone; the hint shows
    /// in it while there is more below.
    @ViewBuilder
    private var hintStrip: some View {
        if overflows {
            HStack {
                Spacer()
                if moreBelow { ScrollForMore().transition(.opacity) }
            }
            .frame(height: 22)
            .padding(.horizontal, 18)
        }
    }

    @ViewBuilder
    private var topBar: some View {
        if flow.showsStepLine || flow.showsCancel {
        HStack(spacing: 8) {
            if flow.showsStepLine {
                StepLine(current: flow.screen) { step in move { $0.go(to: step) } }
            }
            Spacer(minLength: 0)
            // Adding a computer: back to where it was, with nothing changed.
            if flow.showsCancel {
                Button("CANCEL") { app.cancelAdding() }
                    .font(.dot(14))
                    .frame(minWidth: 64, minHeight: 44)
                    .buttonStyle(PressStyle())
                    .keyboardShortcut(.cancelAction)
                    .disabled(checking)
            }
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 18)
        .padding(.top, 8)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch flow.screen {
        case .welcome: welcome
        case .firstOnComputer: firstOnComputer
        case .tailscale: tailscale
        case .computer: computer
        case .scan:
            if case .trouble(let trouble, let host, let name) = failure {
                TroubleView(trouble: trouble, host: host, name: name)
            } else {
                scan
            }
        }
    }

    @ViewBuilder
    private var bottom: some View {
        switch flow.screen {
        case .welcome:
            VStack(spacing: 12) {
                #if DEBUG
                Button("Use local demo (127.0.0.1:8742)") {
                    move { $0.open(.scan) }
                    host = "127.0.0.1:8742"
                    connect()
                }
                .font(.dot(14))
                .foregroundStyle(p.muted)
                .frame(maxWidth: .infinity, minHeight: 44)
                #endif
                Button { move { $0.haveCode() } } label: { DashedLabel(text: "I have a code ▸ scan") }
                    .buttonStyle(PressStyle())
                row(primary: "START ▶\u{FE0E}")
            }
        case .firstOnComputer:
            row(primary: "I HAVE BOTH ▶\u{FE0E}")
        case .tailscale:
            VStack(spacing: 8) {
                Button("I have a code ▸ scan") { move { $0.haveCode() } }
                    .font(.dot(14))
                    .foregroundStyle(p.muted)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .buttonStyle(PressStyle())
                row(primary: "IT'S ON ▶\u{FE0E}")
            }
        case .computer:
            row(primary: "I SEE THE CODE ▶\u{FE0E}")
        case .scan:
            if case .trouble = failure {
                HStack(spacing: 12) {
                    BackButton { failure = nil }.disabled(checking)
                    Button { if let tried { connect(tried) } } label: {
                        PrimaryLabel(text: checking ? "CONNECTING…" : "TRY AGAIN ▶\u{FE0E}")
                    }
                    .buttonStyle(PressStyle())
                    .disabled(checking)
                }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    if flow.showsBack { BackButton { move { $0.back() } }.disabled(checking) }
                    // The scanner feeds the "Add mybox?" sheet, as a link from the Camera does.
                    ScanButton()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// ◀ (where there is one) and the primary button, which moves the guide on.
    private func row(primary: String) -> some View {
        HStack(spacing: 12) {
            if flow.showsBack { BackButton { move { $0.back() } } }
            Button { move { $0.next() } } label: { PrimaryLabel(text: primary) }
                .buttonStyle(PressStyle())
        }
    }

    /// Every move through the guide drops the last failure: it belongs to step 3 as it was.
    private func move(_ change: (inout GuideFlow) -> Void) {
        change(&flow)
        failure = nil
    }

    // MARK: - Screens

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("POCKET").font(.dot(34))
                    Text("ポケット").font(.dot(13)).foregroundStyle(p.muted)
                }
                Spacer()
                Sheep(mood: .greeting)
            }
            .padding(.top, 8)
            Text("Follow and answer your Claude Code sessions from this phone.")
                .font(.dot(17))
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 2) {
                needsRow(.claudeCode, Text("Claude Code, running in herdr on your computer"),
                         Text("Claude Code is Anthropic\u{2019}s coding assistant for the terminal. herdr is a terminal that keeps several sessions side by side. Pocket shows the sessions running in it.")) {
                    quietButton("Don\u{2019}t have them yet? ▸") { move { $0.showFirstOnComputer() } }
                }
                needsRow(.tailscale, Text("Tailscale, on the computer and on this phone"),
                         Text("A free app that links your own devices in a private network. Pocket uses it so only you can reach your computer."))
                needsRow(.program, Text("A small program on the computer"),
                         Text("Pocket for Mac, or \(monoRun(PocketInstall.command)) in a terminal. It passes your sessions on to this phone, and listens only on your own Tailscale network."))
            }
            .font(.dot(15))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 8)
            .doubleBorder()
            .boxTag("POCKET NEEDS")
            VStack(alignment: .leading, spacing: 8) {
                Text("It all stays on your own Tailscale network. There is no account.")
                Text("About ten minutes, with your computer in front of you.")
            }
            .font(.dot(14))
            .foregroundStyle(p.muted)
            .fixedSize(horizontal: false, vertical: true)
            // The built-in demo (docs/design.md section 19), for App Review and the curious.
            quietButton("No computer at hand? Try the demo ▸") { app.startDemo() }
                .accessibilityHint("Shows Pocket with made-up sessions. Nothing is sent or stored.")
        }
    }

    private func needsRow(_ row: NeedsRow, _ title: Text, _ detail: Text) -> some View {
        needsRow(row, title, detail) { EmptyView() }
    }

    private func needsRow<Extra: View>(_ row: NeedsRow, _ title: Text, _ detail: Text,
                                       @ViewBuilder extra: () -> Extra) -> some View {
        NeedsRowView(title: title, detail: detail, open: openNeed == row, toggle: {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                openNeed = NeedsRow.toggled(openNeed, tapping: row)
            }
        }, extra: extra)
        .id(row)
    }

    private var firstOnComputer: some View {
        VStack(alignment: .leading, spacing: 20) {
            GuideHeading(title: "FIRST, ON YOUR COMPUTER") { GuideIcon(rows: GuideIcon.terminal) }
            Text("Pocket shows Claude Code sessions that run in herdr. Get these two first.")
                .font(.dot(15))
            VStack(alignment: .leading, spacing: 8) {
                Text("Install it, start it once and sign in.").font(.dot(15))
                Text("claude.com/claude-code").font(.mono(14)).textSelection(.enabled)
            }
            .boxed("1. Claude Code")
            VStack(alignment: .leading, spacing: 8) {
                Text("A terminal that keeps your Claude sessions side by side. Start Claude Code inside it.")
                    .font(.dot(15))
                Text("github.com/herdrdev/herdr").font(.mono(14)).textSelection(.enabled)
                Text("Then, once:").font(.dot(15)).padding(.top, 4)
                Text("herdr integration install claude").font(.mono(14)).textSelection(.enabled)
            }
            .boxed("2. herdr")
            Text("It worked when \(monoRun("herdr status")) says running, and \(monoRun("claude")) starts in a herdr pane.")
                .font(.dot(14))
            VStack(alignment: .leading, spacing: 8) {
                ShareLink(item: "https://claude.com/claude-code\nhttps://github.com/herdrdev/herdr") {
                    BorderedLabel(text: "SHARE THESE LINKS")
                }
                .buttonStyle(PressStyle())
                Text("Send them to yourself and open them on the computer.")
                    .font(.dot(13)).foregroundStyle(p.muted)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var tailscale: some View {
        VStack(alignment: .leading, spacing: 20) {
            GuideHeading(title: "TAILSCALE ON THIS PHONE") { GuideIcon(rows: GuideIcon.phoneAndComputer) }
            Text("Tailscale connects this phone to your computer, privately.").font(.dot(15))
            VStack(alignment: .leading, spacing: 10) {
                Text("1. Install Tailscale and open it.")
                Text("2. Sign in with the same account as on your computer.")
                Text("3. Turn it on. It says \u{201C}Connected\u{201D}.")
            }
            .font(.dot(15))
            .boxed(nil)
            QuietLink(title: "Get Tailscale", url: SetupLinks.tailscaleURL).font(.dot(15))
            GuideRule()
            VStack(alignment: .leading, spacing: 8) {
                Text("No Tailscale on the computer yet? Install it there too, with the same account.")
                    .font(.dot(14)).foregroundStyle(p.muted)
                Text("tailscale.com/download").font(.mono(14)).textSelection(.enabled)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Step 2: Pocket for Mac, or the terminal. One tab shows at a time; the screen scrolls.
    private var computer: some View {
        VStack(alignment: .leading, spacing: 18) {
            GuideHeading(title: "ON YOUR COMPUTER") { GuideIcon(rows: GuideIcon.install) }
            TabPicker(selected: flow.computerTab) { tab in flow.choose(tab) }
            switch flow.computerTab {
            case .mac: macTab
            case .linux: linuxTab
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var macTab: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Get Pocket for Mac. It sets up the Mac in a few clicks and shows a code for this phone.")
                .font(.dot(15))
            MonoBox(text: PocketInstall.macDownload)
            copyButton(PocketInstall.macDownload, title: "COPY THE LINK",
                       hint: "Copies the download link, for pasting on your Mac")
            Bullet("On a Mac with your Apple ID: tap COPY here, then paste in the Mac\u{2019}s browser. It crosses over by itself.")
                .font(.dot(14))
            VStack(alignment: .leading, spacing: 8) {
                Bullet("Or send it over: SHARE, then AirDrop to your Mac.", muted: true).font(.dot(14))
                ShareLink(item: PocketInstall.macDownload) { DashedLabel(text: "SHARE…") }
                    .buttonStyle(PressStyle())
            }
            Text("Open Pocket on the Mac and follow it. It worked when the Mac shows a square code.")
                .font(.dot(14))
                .foregroundStyle(p.muted)
        }
    }

    /// The terminal way, for Linux and for a Mac without Pocket for Mac: install, then setup.
    private var linuxTab: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("In a terminal on the computer. On a Mac this works too, without Pocket for Mac.")
                .font(.dot(14))
                .foregroundStyle(p.muted)
            Text("1. Paste this line. It installs the small program.").font(.dot(15))
            MonoBox(text: PocketInstall.line)
            copyButton(PocketInstall.line, title: "COPY THE LINE",
                       hint: "Copies the install line, for pasting on your computer")
            VStack(alignment: .leading, spacing: 8) {
                Bullet("On a Mac with your Apple ID, COPY crosses over by itself. Elsewhere, send the line to yourself.",
                       muted: true).font(.dot(14))
                ShareLink(item: PocketInstall.line) { DashedLabel(text: "SHARE…") }
                    .buttonStyle(PressStyle())
            }
            Text("It worked when it ends with \(monoRun("✓ Installed: \(PocketInstall.command)"))")
                .font(.dot(14))
            GuideRule()
            Text("2. With herdr running, type:").font(.dot(15))
            MonoBox(text: "\(PocketInstall.command) setup")
            VStack(alignment: .leading, spacing: 10) {
                Bullet("It asks a few questions. Enter takes the suggested answer.")
                Bullet("If it shows a Tailscale link: open it, approve, and setup goes on by itself.")
                Bullet("Say yes to \u{201C}Always on\u{201D}, so it keeps running.")
            }
            .font(.dot(14))
            HStack(alignment: .bottom, spacing: 12) {
                Text("It worked when it ends with \(monoRun("✓ The backend is running")) and a square code.")
                    .font(.dot(14))
                    .frame(maxWidth: .infinity, alignment: .leading)
                GuideIcon(rows: GuideIcon.code, pixel: 2)
            }
        }
    }

    /// The main COPY button: the general pasteboard, so Universal Clipboard carries it to a Mac.
    /// It says COPIED for a moment.
    private func copyButton(_ text: String, title: String, hint: String) -> some View {
        Button { copy(text) } label: { PrimaryLabel(text: copied == text ? "COPIED" : title, height: 52) }
            .buttonStyle(PressStyle())
            .accessibilityHint(hint)
    }

    private var scan: some View {
        VStack(alignment: .leading, spacing: 18) {
            GuideHeading(title: "ADD YOUR COMPUTER") { GuideIcon(rows: GuideIcon.code) }
            Text("Point this phone at the code on your computer.").font(.dot(15))
            Text("No code on screen? On a Mac: \u{201C}Pairing code\u{2026}\u{201D} under the sheep in the menu bar. In a terminal: \(monoRun("\(PocketInstall.command) pair"))")
                .font(.dot(14))
                .foregroundStyle(p.muted)
            GuideRule()
            VStack(alignment: .leading, spacing: 8) {
                Text("Or enter the host the computer shows:").font(.dot(14))
                TextField("mybox.tail1234.ts.net", text: $host)
                    .font(.mono(16, relativeTo: .body))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .onSubmit { connect() }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 52)
                    .doubleBorder()
                    .accessibilityLabel("Host")
                Button { connect() } label: {
                    BorderedLabel(text: checking ? "CONNECTING…" : "CONNECT ▶\u{FE0E}")
                }
                .buttonStyle(PressStyle())
                .disabled(checking || isEmpty)
                .opacity(isEmpty ? 0.4 : 1)
            }
            if case .text(let title, let detail, let link) = failure {
                ProblemBox(title: title, detail: detail, tailscaleLink: link)
            }
            if flow.showsNotSetUp {
                quietButton("This computer isn't set up yet ▸") { move { $0.notSetUp() } }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func quietButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).underline().font(.dot(14))
        }
        .frame(minHeight: 44)
        .buttonStyle(PressStyle())
    }

    // MARK: - Actions

    private var isEmpty: Bool { host.trimmingCharacters(in: .whitespaces).isEmpty }

    private func copy(_ text: String) {
        UIPasteboard.general.string = text
        copied = text
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            if copied == text { copied = nil }
        }
    }

    private func connect() {
        guard !isEmpty else { return }
        guard let config = ServerConfig(host: host) else {
            failure = .text(title: "That isn't a host name.", detail: "Enter something like mybox.tail1234.ts.net.",
                            tailscaleLink: false)
            return
        }
        connect(config)
    }

    private func connect(_ config: ServerConfig) {
        checking = true
        tried = config
        Task {
            defer { checking = false }
            if let e = await app.checkAndAdd(config) {
                failure = ConnectFailure(e, host: config.host, name: nil)
            } else {
                failure = nil
            }
        }
    }

    #if DEBUG
    private static let endID = "end"

    /// Simulator checks: `-guideStep <screen>` opens a screen (welcome, firstOnComputer,
    /// tailscale, computer, scan; the old install and setup open computer on LINUX);
    /// `-guideTab <tab>` picks step 2's tab (mac, linux) and opens step 2 when no screen is given;
    /// `-welcomeOpen <row>` opens a POCKET NEEDS row (claudeCode, tailscale, program);
    /// `-guideTrouble <case>` shows "It doesn't connect" for a case without a real error;
    /// `-setupHost <host>` types a host on step 3 and presses CONNECT.
    private func debugLaunch() {
        let d = UserDefaults.standard
        var tab = d.string(forKey: "guideTab").flatMap(ComputerTab.init(rawValue:))
        var screen = d.string(forKey: "guideStep").flatMap { raw -> GuideScreen? in
            if raw == "install" || raw == "setup" {
                tab = tab ?? .linux
                return .computer
            }
            return GuideScreen(rawValue: raw)
        }
        if screen == nil, tab != nil { screen = .computer }
        if let screen { move { $0.open(screen, tab: tab) } }
        if let raw = d.string(forKey: "welcomeOpen"), let row = NeedsRow(rawValue: raw) {
            openNeed = row
        }
        if let raw = d.string(forKey: "guideTrouble"), let trouble = ConnectTrouble(rawValue: raw) {
            move { $0.open(.scan) }
            host = "mybox.tail1234.ts.net"
            tried = ServerConfig(host: host)
            failure = .trouble(trouble, host: host, name: "mybox")
        }
        if let typed = d.string(forKey: "setupHost") {
            if flow.screen != .scan { move { $0.open(.scan) } }
            host = typed
            connect()
        }
    }
    #endif
}

private extension View {
    /// A double-bordered box of the guide, with an optional tag on its top border.
    @ViewBuilder
    func boxed(_ tag: String?) -> some View {
        let box = frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.top, tag == nil ? 14 : 20)
            .padding(.bottom, 14)
            .doubleBorder()
        if let tag { box.boxTag(tag) } else { box }
    }
}
