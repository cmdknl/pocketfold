import SwiftUI

/// The setup window (docs/mac-app.md): the header with the steps, the step, and the buttons.
struct SetupView: View {
    static let size = CGSize(width: 600, height: 720)

    @Environment(\.palette) private var p
    @Bindable var model: SetupModel
    /// The window is in front.
    var isKey = true
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if model.isTooOld {
                Text(BackendError.tooOldMessage).font(.dot(16)).wrapping()
                Spacer()
            } else {
                // Outside the scrolling part, so a step never opens without it.
                heading
                ScrollView {
                    content.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 8)
                }
                .scrollBounceBehavior(.basedOnSize)
                .id(model.step)
                buttons
            }
        }
        .padding(.horizontal, 32)
        // The title bar already leaves room above.
        .padding(.top, 12)
        .padding(.bottom, 28)
        .frame(width: Self.size.width, height: Self.size.height)
        // In the margin, so the steps look as they do in a real run.
        .overlay(alignment: .bottom) {
            if model.isReadOnly {
                Text("READ-ONLY RUN · nothing on this Mac is changed")
                    .font(.dot(12)).foregroundStyle(p.muted).padding(.bottom, 8)
            }
        }
        .foregroundStyle(p.fg)
        .background(p.bg)
        .task(id: looking) { await look() }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text("POCKET FOR MAC")
            Spacer()
            if model.step != .welcome {
                ForEach(Array(["CHECK", "WHO", "TURN ON", "PHONE"].enumerated()), id: \.offset) { i, word in
                    let now = model.step.rawValue == i + 1
                    if i > 0 { Text("·").accessibilityHidden(true) }
                    Text("\(i + 1) \(word)")
                        .foregroundStyle(now ? p.bg : p.muted)
                        .padding(.horizontal, now ? 6 : 0)
                        .padding(.vertical, 3)
                        .background(now ? p.fg : .clear, in: RoundedRectangle(cornerRadius: 2))
                        .accessibilityAddTraits(now ? .isSelected : [])
                }
            }
        }
        .font(.dot(12))
        .foregroundStyle(p.muted)
        .frame(height: 20)
    }

    @ViewBuilder private var heading: some View {
        switch model.step {
        case .welcome: WelcomeHeading()
        case .check:
            HStack {
                Heading(text: "WHAT THIS MAC NEEDS")
                Spacer()
                TerminalIcon()
            }
        case .who: Heading(text: "WHO MAY USE IT")
        case .turnOn: Heading(text: "TURN IT ON")
        case .phone: Heading(text: "ADD THIS MAC IN POCKET")
        }
    }

    @ViewBuilder private var content: some View {
        switch model.step {
        case .welcome: WelcomeStep()
        case .check: CheckStep(model: model)
        case .who: WhoStep(model: model)
        case .turnOn: TurnOnStep(model: model)
        case .phone: PhoneStep(model: model)
        }
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            switch model.step {
            case .welcome:
                PrimaryButton(title: "SET UP THIS MAC ▶\u{FE0E}") { model.goOn() }
            case .check:
                BorderedButton(title: "CHECK AGAIN") { Task { await model.refreshCheck() } }
                next
            case .who, .turnOn:
                back
                next
            case .phone:
                back
                PrimaryButton(title: "DONE", action: close)
            }
        }
    }

    private var next: some View {
        PrimaryButton(title: "CONTINUE ▶\u{FE0E}") { model.goOn() }.disabled(!model.canContinue)
    }

    private var back: some View {
        BorderedButton(title: "◀\u{FE0E}") { model.goBack() }
            .disabled(!model.canGoBack)
            .accessibilityLabel("Back")
    }

    // Steps 1 and 4 look again every few seconds while the window is in front.
    private struct Looking: Equatable { var step: SetupStep, isKey: Bool }
    private var looking: Looking { Looking(step: model.step, isKey: isKey) }

    private func look() async {
        guard model.step == .check || model.step == .phone else { return }
        repeat {
            if model.step == .check { await model.refreshCheck() } else { await model.refreshPairing() }
            try? await Task.sleep(for: SetupModel.checkEvery)
        } while isKey && !Task.isCancelled
    }
}

struct WelcomeHeading: View {
    @Environment(\.palette) private var p

    var body: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text("POCKET").font(.dot(34)).accessibilityAddTraits(.isHeader)
                Text("ポケット · for Mac").font(.dot(13)).foregroundStyle(p.muted)
            }
            Spacer()
            Sheep()
        }
    }
}

struct WelcomeStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Pocket for Mac keeps a small server running on this Mac, so Pocket on your phone can follow and answer your Claude Code sessions.")
                .font(.dot(16)).lineSpacing(4).wrapping()
            VStack(alignment: .leading, spacing: 12) {
                FieldLabel(text: "WHAT IT DOES")
                bullet("Runs the server while you are logged in, and starts it again if it stops.")
                bullet("Sits in the menu bar, where you turn it on and off.")
                bullet("Shows the code your phone scans to connect.")
            }
            .box()
            Muted("It listens only on your own Tailscale network. There is no account, and nothing goes through anyone else's server.")
            Muted("About five minutes.")
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("·").accessibilityHidden(true)
            Text(text).wrapping()
        }
        .font(.dot(14))
    }
}

struct CheckStep: View {
    let model: SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Muted("Pocket looked for these. Everything stays on this Mac.", size: 14)
            if let error = model.checkError { Text(error.message).font(.dot(14)).wrapping() }
            if let list = model.checkList {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(list.rows) { row in
                        if row != list.rows.first { Rule() }
                        rowView(row)
                    }
                }
                .box()
                if list.hasEarlierInstall {
                    Muted("This Mac already runs Pocket's server from an earlier install. Pocket for Mac takes it over in step 3; your settings stay.")
                }
            }
        }
    }

    private func rowView(_ row: CheckList.Row) -> some View {
        StateRow(mark: row.mark.rawValue, name: row.name, isOpen: !row.sentences.isEmpty || row.action != nil) {
            switch row.detail {
            case .plain(let text): Muted(text)
            case .badge(let text): Badge(text: text)
            }
        } opened: {
            ForEach(row.sentences, id: \.self) { Muted($0) }
            switch row.action {
            case .link(let title, let url): QuietLink(title: title, url: url)
            case .openTailscale:
                BorderedButton(title: "OPEN TAILSCALE", height: 44) { Opener.tailscale(cli: model.check?.tailscale?.cli) }
            case .adminConsole:
                BorderedButton(title: "OPEN THE ADMIN CONSOLE ↗\u{FE0E}", height: 44) { Opener.open(Links.adminConsole) }
            case nil: EmptyView()
            }
        }
    }
}

struct TurnOnStep: View {
    let model: SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Muted("Pocket does these three things, then the server runs.", size: 14)
            VStack(alignment: .leading, spacing: 12) {
                row("Settings saved", .done)
                Rule()
                row("Share with your own devices", model.share)
                Rule()
                row("Start the server", model.server)
            }
            .box()
            ForEach(model.warnings, id: \.self) { Muted($0) }
            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: Binding(get: { model.atLogin == .on }, set: { model.setAtLogin($0) })) {
                    Text(model.atLogin.label).font(.dot(14))
                }
                .toggleStyle(TickStyle(isMixed: model.atLogin == .serverOnly))
                Muted("The menu bar icon and the server. When this is off, the server runs only while Pocket is open.")
            }
            Muted("Only devices on your own Tailscale network can reach it. Pocket never puts it on the public internet.")
        }
    }

    private func row(_ name: String, _ state: TurnOnState) -> some View {
        StateRow(mark: mark(state), name: name, isOpen: state.opens) {
            switch state {
            case .next: Muted("next")
            case .working: Muted("working")
            case .done: Muted("done")
            case .left: Muted("left as it is")
            case .waiting: Badge(text: "WAITING FOR YOU")
            case .taken: Badge(text: "IN USE")
            case .problem: Badge(text: "NEEDS YOU")
            }
        } opened: {
            switch state {
            case .next, .working, .done, .left: EmptyView()
            case .waiting(let url):
                Muted("Tailscale asks for your OK the first time. Approve it in the browser, and Pocket goes on by itself.")
                BorderedButton(title: "APPROVE IN BROWSER ↗\u{FE0E}", height: 44) { Opener.open(url) }
            case .taken(let sentence):
                Muted(sentence)
                HStack(spacing: 12) {
                    BorderedButton(title: "USE IT FOR POCKET", height: 44) { model.useForPocket() }
                    BorderedButton(title: "LEAVE IT", height: 44) { model.leaveIt() }
                }
            case .problem(let sentence):
                Muted(sentence).textSelection(.enabled)
                BorderedButton(title: "TRY AGAIN", height: 44) { model.tryAgain() }
            }
        }
    }

    private func mark(_ state: TurnOnState) -> String {
        switch state {
        case .done: "✓"
        case .next, .left: "·"
        case .working, .waiting: "…"
        case .taken, .problem: "!"
        }
    }
}

struct PhoneStep: View {
    let model: SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 24) {
                if let link = model.pairing?.link { PairingCode(link: link) }
                VStack(alignment: .leading, spacing: 12) {
                    Text("On your phone:")
                    Text("1. Open Pocket.")
                    Text("2. Tap SCAN QR CODE.")
                    Text("3. Point it at this code.")
                }
                .font(.dot(15))
            }
            PairingState(pairing: model.pairing, error: model.pairError)
            Muted("No Pocket on your phone yet? Get it from the App Store, then come back to this code.")
            Muted("You can close this window. The code is always under “Pairing code…” in the menu bar.")
        }
    }
}
