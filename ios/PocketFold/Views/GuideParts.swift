import SwiftUI

// The pieces the guided first start is built from (docs/design.md section 17), and its
// "It doesn't connect" screen, which the pairing sheet shows too. No red anywhere in them.

/// `1 TAILSCALE · 2 COMPUTER · 3 SCAN`, like the quest progress line: the current step
/// inverted. Each step can be tapped, back or ahead.
struct StepLine: View {
    @Environment(\.palette) private var p
    let current: GuideScreen
    let go: (GuideScreen) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(GuideScreen.steps.enumerated()), id: \.offset) { i, step in
                if i > 0 { Text("·").foregroundStyle(p.muted).accessibilityHidden(true) }
                let now = step == current
                Button { go(step) } label: {
                    Text("\(step.stepNumber!) \(step.stepWord)")
                        .foregroundStyle(now ? p.bg : p.muted)
                        .padding(.horizontal, now ? 4 : 0)
                        .background(now ? p.fg : .clear, in: RoundedRectangle(cornerRadius: 2))
                        .frame(minHeight: 44)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Step \(step.stepNumber!), \(step.stepWord.lowercased())")
                .accessibilityAddTraits(now ? .isSelected : [])
            }
        }
        .font(.dot(12))
        .tracking(0.6)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }
}

/// Step 2's MAC and LINUX: two halves of one bordered bar, the chosen one inverted like the step
/// line. Not a system segmented control.
struct TabPicker: View {
    @Environment(\.palette) private var p
    let selected: ComputerTab
    let choose: (ComputerTab) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(ComputerTab.allCases, id: \.self) { tab in
                let now = tab == selected
                Button { choose(tab) } label: {
                    Text(tab.word)
                        .font(.dot(15))
                        .tracking(0.6)
                        .foregroundStyle(now ? p.bg : p.muted)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(now ? p.fg : .clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityAddTraits(now ? .isSelected : [])
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(p.border, lineWidth: 2) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Your computer")
    }
}

/// "▼ scroll for more", as on Pocket for Mac's folder list: over the bottom edge of a guide screen
/// while it goes on below, gone at its end. On a small `bg` plate, so it reads over the text it
/// covers. Not tappable and hidden from VoiceOver, which reads the whole screen anyway.
struct ScrollForMore: View {
    @Environment(\.palette) private var p

    var body: some View {
        Text("▼\u{FE0E} scroll for more")
            .font(.dot(12))
            .tracking(0.6)
            .foregroundStyle(p.muted)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(p.bg, in: RoundedRectangle(cornerRadius: 4))
            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(p.rule, lineWidth: 1) }
            .padding(.trailing, 18)
            .padding(.bottom, 6)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// A screen's heading, with its pixel drawing to the right.
struct GuideHeading<Art: View>: View {
    let title: String
    @ViewBuilder var art: Art

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title)
                .font(.dot(24))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            art
        }
    }
}

/// A line or command to type, in mono, in a double-bordered box; selectable.
struct MonoBox: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.mono(15, relativeTo: .body))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .doubleBorder()
    }
}

/// A bullet row, with a small ·. ▶ is kept for what can be tapped.
struct Bullet: View {
    @Environment(\.palette) private var p
    let text: Text
    var muted = false

    init(_ text: Text, muted: Bool = false) {
        self.text = text
        self.muted = muted
    }

    init(_ string: String, muted: Bool = false) {
        self.init(Text(string), muted: muted)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("·").foregroundStyle(p.muted).accessibilityHidden(true)
            text.foregroundStyle(muted ? p.muted : p.fg)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A POCKET NEEDS row on Welcome: ▶ and the need; tapped, ▼ and a short muted explanation
/// under it. The whole row is the tap target.
struct NeedsRowView<Extra: View>: View {
    @Environment(\.palette) private var p
    let title: Text
    let detail: Text
    let open: Bool
    let toggle: () -> Void
    @ViewBuilder var extra: Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: toggle) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(open ? "▼\u{FE0E}" : "▶\u{FE0E}")
                        .font(.dot(11))
                        .foregroundStyle(p.muted)
                        .frame(width: 12, alignment: .leading)
                    title
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            .accessibilityHint(open ? "Hides the explanation" : "Shows what this is")
            .accessibilityAddTraits(.isButton)
            if open {
                VStack(alignment: .leading, spacing: 6) {
                    detail
                        .font(.dot(14))
                        .foregroundStyle(p.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    extra
                }
                .padding(.leading, 20)
                .padding(.bottom, 6)
                .transition(.opacity)
            }
        }
    }
}

/// A command or address inside running text. Its hyphens don't break (`pocketfold` stays
/// whole); a command to copy goes in a `MonoBox` instead, with plain hyphens.
func monoRun(_ text: String, size: CGFloat = 14) -> Text {
    Text(text.replacingOccurrences(of: "-", with: "\u{2011}")).font(.mono(size, relativeTo: .body))
}

/// A thin rule between parts of a screen.
struct GuideRule: View {
    @Environment(\.palette) private var p
    var body: some View { Rectangle().fill(p.rule).frame(height: 2) }
}

/// The filled main button.
struct PrimaryLabel: View {
    @Environment(\.palette) private var p
    let text: String
    var height: CGFloat = 60

    var body: some View {
        Text(text)
            .font(.dot(18))
            .frame(maxWidth: .infinity, minHeight: height)
            .foregroundStyle(p.bg)
            .background(p.fg, in: RoundedRectangle(cornerRadius: 6))
    }
}

/// A plain bordered button, like CANCEL beside ADD.
struct BorderedLabel: View {
    @Environment(\.palette) private var p
    let text: String
    var height: CGFloat = 52

    var body: some View {
        Text(text)
            .font(.dot(16))
            .frame(maxWidth: .infinity, minHeight: height)
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(p.border, lineWidth: 2) }
    }
}

/// The dashed button, like + Add computer.
struct DashedLabel: View {
    @Environment(\.palette) private var p
    let text: String

    var body: some View {
        Text(text)
            .font(.dot(15))
            .frame(maxWidth: .infinity, minHeight: 48)
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(p.border, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
            }
    }
}

/// ◀, bordered, 60 pt: the bottom row's back button.
struct BackButton: View {
    @Environment(\.palette) private var p
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("◀\u{FE0E}")
                .font(.dot(22))
                .frame(width: 60, height: 60)
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(p.border, lineWidth: 2) }
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Back")
    }
}

/// "It doesn't connect": the case's sentence with the puzzled sheep, WHERE IT STOPS with the ×
/// before the part that failed, and CHECK, IN THIS ORDER.
struct TroubleView: View {
    @Environment(\.palette) private var p
    let trouble: ConnectTrouble
    let host: String
    /// The computer's name as the app shows it.
    let name: String

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .bottom, spacing: 12) {
                Text(trouble.title(name))
                    .font(.dot(22))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                Sheep(mood: .puzzled).padding(.top, 20)
            }
            chain
            VStack(alignment: .leading, spacing: 12) {
                Text("CHECK, IN THIS ORDER").font(.dot(12)).foregroundStyle(p.muted)
                ForEach(Array(trouble.checks(host: host).enumerated()), id: \.offset) { i, check in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(i + 1).").font(.dot(15)).foregroundStyle(p.muted)
                        VStack(alignment: .leading, spacing: 6) {
                            line(check).font(.dot(15)).fixedSize(horizontal: false, vertical: true)
                            switch check.link {
                            case .tailscale:
                                QuietLink(title: "Open Tailscale", url: SetupLinks.tailscaleURL).font(.dot(14))
                            case .adminConsole:
                                QuietLink(title: "Open the admin console", url: SetupLinks.adminConsoleURL)
                                    .font(.dot(14))
                            case nil:
                                EmptyView()
                            }
                        }
                    }
                }
            }
        }
    }

    private func line(_ check: ConnectTrouble.Check) -> Text {
        guard let mono = check.mono else { return Text(check.text) }
        return Text("\(check.text) \(monoRun(mono))")
    }

    private var chain: some View {
        let stop = trouble.stopsBefore
        return HStack(spacing: 6) {
            ForEach(ConnectTrouble.Part.allCases, id: \.self) { part in
                if part == stop {
                    Text("×")
                        .foregroundStyle(p.bg)
                        .padding(.horizontal, 4)
                        .background(p.fg, in: RoundedRectangle(cornerRadius: 2))
                } else if part.rawValue > 0 {
                    Text("·").foregroundStyle(p.muted)
                }
                Text(label(part))
                    .foregroundStyle(part.rawValue >= stop.rawValue ? p.muted : p.fg)
            }
        }
        .font(.dot(13))
        .tracking(0.6)
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.top, 18)
        .padding(.bottom, 14)
        .doubleBorder()
        .boxTag("WHERE IT STOPS")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Where it stops: before \(label(stop).lowercased())")
    }

    private func label(_ part: ConnectTrouble.Part) -> String {
        switch part {
        case .phone: "PHONE"
        case .tailscale: "TAILSCALE"
        case .computer: name.uppercased()
        case .backend: "BACKEND"
        }
    }
}

/// Today's text for an error that doesn't point at one part (and a host that isn't one).
struct ProblemBox: View {
    @Environment(\.palette) private var p
    let title: String
    let detail: String
    var tailscaleLink = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.dot(15))
            Text(detail).font(.dot(13)).foregroundStyle(p.muted)
            if tailscaleLink { SetupLinks.tailscale.font(.dot(13)) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .doubleBorder()
    }
}

/// What a failed CONNECT or ADD shows: one of the cases, or today's text.
enum ConnectFailure: Equatable {
    case trouble(ConnectTrouble, host: String, name: String)
    case text(title: String, detail: String, tailscaleLink: Bool)

    init(_ error: PocketError, host: String, name: String?) {
        if let trouble = ConnectTrouble.diagnose(error) {
            self = .trouble(trouble, host: host, name: name ?? ServerConfig.name(of: host))
        } else {
            let text = error.explanation(host: host, name: name)
            self = .text(title: text.title, detail: text.detail, tailscaleLink: error.isUnreachable)
        }
    }
}
