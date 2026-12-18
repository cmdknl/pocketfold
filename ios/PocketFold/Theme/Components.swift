import SwiftUI

/// The handheld double border: two thin lines with a gap, like a 90s text box.
struct DoubleBorder: ViewModifier {
    @Environment(\.palette) private var p
    var fill: Color?
    var color: Color?

    func body(content: Content) -> some View {
        let line = color ?? p.border
        content
            .background(fill ?? p.panel, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                ZStack {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(line, lineWidth: 1.5)
                    RoundedRectangle(cornerRadius: 3).strokeBorder(line, lineWidth: 1.5).padding(3.5)
                }
                .allowsHitTesting(false)
            }
    }
}

/// A small label sitting on a box's top border, e.g. CLAUDE.
struct BoxTag: ViewModifier {
    @Environment(\.palette) private var p
    let text: String

    func body(content: Content) -> some View {
        content.overlay(alignment: .topLeading) {
            Text(text)
                .font(.dot(12, relativeTo: .caption))
                .foregroundStyle(p.muted)
                .padding(.horizontal, 6)
                .background(p.bg)
                .offset(x: 10, y: -9)
                .accessibilityHidden(true)
        }
    }
}

/// A filled name tag on a box's top border, like an RPG speaker name: CLAUDE, YOU.
struct NamePlate: ViewModifier {
    @Environment(\.palette) private var p
    let text: String
    var trailing = false

    func body(content: Content) -> some View {
        content.overlay(alignment: trailing ? .topTrailing : .topLeading) {
            Text(text)
                .font(.dot(12, relativeTo: .caption))
                .tracking(0.8)
                .foregroundStyle(trailing ? p.fg : p.bg)
                .padding(.horizontal, 7)
                .padding(.vertical, 1)
                .background(trailing ? p.bg : p.fg, in: RoundedRectangle(cornerRadius: 2))
                .overlay { if trailing { RoundedRectangle(cornerRadius: 2).strokeBorder(p.border, lineWidth: 1) } }
                .offset(x: trailing ? -10 : 10, y: -10)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    func namePlate(_ text: String, trailing: Bool = false) -> some View {
        modifier(NamePlate(text: text, trailing: trailing))
    }

    func doubleBorder(fill: Color? = nil, color: Color? = nil) -> some View {
        modifier(DoubleBorder(fill: fill, color: color))
    }

    func boxTag(_ text: String) -> some View {
        modifier(BoxTag(text: text))
    }
}

/// Dims slightly while pressed; the handheld look has no system highlight.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

extension EnvironmentValues {
    /// True for the first screen of the iPad's right column: nothing under it to go back to,
    /// the list is beside it.
    @Entry var isColumnRoot = false
}

/// Widest the chat, answer and new-session content gets on an iPad. A phone is narrower, so this
/// never applies there.
let readableWidth: CGFloat = 720

extension View {
    /// Caps the width at `readableWidth` and centres the result.
    func readableColumn() -> some View {
        frame(maxWidth: readableWidth).frame(maxWidth: .infinity)
    }
}

/// Screen header: back button, title and project, and an optional trailing view.
struct ScreenHeader<Trailing: View>: View {
    @Environment(\.palette) private var p
    @Environment(\.isColumnRoot) private var isColumnRoot
    let title: String
    let project: String
    let onBack: () -> Void
    /// Project whose badge sits before the title, and the status mark in its corner.
    var badge: String? = nil
    var badgeMark: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            if isColumnRoot {
                Color.clear.frame(width: 8, height: 44)
            } else {
                Button(action: onBack) {
                    Text("◀\u{FE0E}").font(.dot(22)).frame(width: 44, height: 44)
                }
                .buttonStyle(PressStyle())
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Back")
            }
            if let badge {
                ProjectBadge(project: badge, mark: badgeMark, size: 34).padding(.trailing, 4)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.dot(17, relativeTo: .headline)).lineLimit(1)
                Text(project).font(.mono(12, relativeTo: .caption)).foregroundStyle(p.muted).lineLimit(1)
            }
            Spacer(minLength: 8)
            trailing
        }
        .foregroundStyle(p.fg)
        .padding(.leading, 6)
        .padding(.trailing, 12)
        .padding(.bottom, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(p.rule).frame(height: 2) }
    }
}

/// Full-screen message for empty and error states.
struct StateMessage: View {
    @Environment(\.palette) private var p
    let title: String
    let detail: String?
    var action: (label: String, run: () -> Void)?
    /// Adds the Get Tailscale link, for "can't connect".
    var tailscaleLink = false

    var body: some View {
        VStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.dot(17))
                if let detail { Text(detail).font(.dot(14)).foregroundStyle(p.muted) }
                if tailscaleLink { SetupLinks.tailscale.font(.dot(14)) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .doubleBorder()
            if let action {
                Button(action.label, action: action.run)
                    .font(.dot(17))
                    .foregroundStyle(p.bg)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(p.fg, in: RoundedRectangle(cornerRadius: 6))
                    .buttonStyle(PressStyle())
            }
        }
        .foregroundStyle(p.fg)
        .padding(16)
        .readableColumn()
    }
}

/// The setup guide's links, quiet and underlined. They open in Safari or the App Store; the app
/// itself only ever talks to the hosts the user added.
enum SetupLinks {
    static let tailscaleURL = URL(string: "https://apps.apple.com/app/tailscale/id1470499037")!
    /// Where HTTPS certificates are turned on (DNS page of the admin console).
    static let adminConsoleURL = URL(string: "https://login.tailscale.com/admin/dns")!

    static var tailscale: some View { QuietLink(title: "Get Tailscale", url: tailscaleURL) }
}

struct QuietLink: View {
    @Environment(\.palette) private var p
    let title: String
    let url: URL

    var body: some View {
        Link(destination: url) {
            Text(title + " ↗\u{FE0E}").underline().foregroundStyle(p.fg)
        }
        .frame(minHeight: 32)
        .accessibilityHint("Opens in Safari")
    }
}

extension Agent {
    /// One-glyph status for a badge corner: `!` waiting, `…` working, `z` ready, `-` other.
    var statusMark: String {
        switch status {
        case .blocked: "!"
        case .working: "…"
        case .idle, .done: hasTranscript ? "z" : "-"
        case .unknown: "-"
        }
    }

    /// Project and permission mode for screen headers: `pocketfold · auto mode`, or
    /// `pocketfold · mode ?` when the backend couldn't read it.
    var headerSubtitle: String { headerSubtitle(computer: nil) }

    /// With the computer's name when computers are labelled: `pocketfold · linuxbox · auto mode`.
    func headerSubtitle(computer: String?) -> String {
        let place = computer.map { "\(self.place) · \($0)" } ?? self.place
        switch permissionMode {
        case nil: return place
        case .unknown: return "\(place) · mode ?"
        case let mode?: return "\(place) · \(mode.label) mode"
        }
    }
}

extension PocketError {
    /// What went wrong and what to do, for a person.
    /// Can't connect at all: the explanation is worth a Get Tailscale link.
    var isUnreachable: Bool { if case .unreachable = self { true } else { false } }

    /// `name` is the computer's name when the app knows it (`AppModel.name(ofHost:)`).
    func explanation(host: String, name: String? = nil) -> (title: String, detail: String) {
        let name = name ?? ServerConfig.name(of: host)
        switch self {
        case .unreachable:
            return ("Can't reach \(name).", "Is Tailscale on, on this device? Is Pocket's server running on your computer?")
        case .forbidden:
            return ("\(name) doesn't allow this Tailscale login.", "Add your login to allowed_logins on \(host).")
        case .server(let status, let code):
            return ("\(name) answered with an error.", "\(code) (HTTP \(status))")
        case .badResponse:
            return ("\(name) sent something this app doesn't understand.", "The app and backend may be different versions.")
        case .wrongHost:
            return ("That belongs to another computer.", "Go back to the list and open it again.")
        }
    }
}
