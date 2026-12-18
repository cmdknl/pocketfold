import SwiftUI

// From the phone app (ios/PocketFold/Theme/Components.swift and Views/GuideParts.swift), with
// the sizes of the Mac mockups.

/// The handheld double border: two thin lines with a gap, like a 90s text box.
struct DoubleBorder: ViewModifier {
    @Environment(\.palette) private var p

    func body(content: Content) -> some View {
        content
            .background(p.panel, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                ZStack {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(p.border, lineWidth: 1.5)
                    RoundedRectangle(cornerRadius: 3).strokeBorder(p.border, lineWidth: 1.5).padding(3.5)
                }
                .allowsHitTesting(false)
            }
    }
}

extension View {
    func doubleBorder() -> some View { modifier(DoubleBorder()) }

    /// A box the width of the window's text column.
    func box() -> some View {
        frame(maxWidth: .infinity, alignment: .leading).padding(16).doubleBorder()
    }

    /// Wraps instead of being cut off.
    func wrapping() -> some View { fixedSize(horizontal: false, vertical: true) }
}

/// Dims slightly while pressed, and when it's off.
struct PressStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            .contentShape(Rectangle())
    }
}

/// The filled main button, as wide as the row leaves it.
struct PrimaryButton: View {
    @Environment(\.palette) private var p
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.dot(17))
                .frame(maxWidth: .infinity, minHeight: 52)
                .foregroundStyle(p.bg)
                .background(p.fg, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(PressStyle())
        .keyboardShortcut(.defaultAction)
    }
}

struct BorderedButton: View {
    @Environment(\.palette) private var p
    let title: String
    var height: CGFloat = 52
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.dot(15))
                .padding(.horizontal, 20)
                .frame(minHeight: height)
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(p.border, lineWidth: 2) }
        }
        .buttonStyle(PressStyle())
    }
}

/// A muted line to click, like "+ Choose a folder…".
struct QuietButton: View {
    @Environment(\.palette) private var p
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.dot(13)).foregroundStyle(p.muted).frame(minHeight: 20)
        }
        .buttonStyle(PressStyle())
    }
}

struct QuietLink: View {
    @Environment(\.palette) private var p
    let title: String
    let url: URL

    var body: some View {
        Link(destination: url) {
            Text(title + " ↗\u{FE0E}").font(.dot(14)).underline().foregroundStyle(p.fg)
        }
        .accessibilityHint("Opens in your browser")
    }
}

/// A state that needs the user: inverted, never red.
struct Badge: View {
    @Environment(\.palette) private var p
    let text: String

    var body: some View {
        Text(text)
            .font(.dot(12))
            .foregroundStyle(p.bg)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(p.fg, in: RoundedRectangle(cornerRadius: 2))
    }
}

struct Heading: View {
    let text: String

    var body: some View {
        Text(text).font(.dot(22)).accessibilityAddTraits(.isHeader)
    }
}

/// A field's label in small capitals.
struct FieldLabel: View {
    @Environment(\.palette) private var p
    let text: String

    var body: some View { Text(text).font(.dot(12)).foregroundStyle(p.muted) }
}

struct Muted: View {
    @Environment(\.palette) private var p
    let text: String
    var size: CGFloat = 13

    init(_ text: String, size: CGFloat = 13) {
        self.text = text
        self.size = size
    }

    var body: some View {
        Text(text).font(.dot(size)).lineSpacing(3).foregroundStyle(p.muted).wrapping()
    }
}

struct Rule: View {
    @Environment(\.palette) private var p
    var body: some View { Rectangle().fill(p.rule).frame(height: 1) }
}

/// A square tick box: filled when on.
struct TickStyle: ToggleStyle {
    /// Half on: a dash in the box.
    var isMixed = false
    @Environment(\.palette) private var p

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 10) {
                Rectangle()
                    .fill(configuration.isOn ? p.fg : .clear)
                    .overlay { Rectangle().strokeBorder(p.fg, lineWidth: 2) }
                    .overlay {
                        if isMixed { Rectangle().fill(p.fg).frame(width: 8, height: 2) }
                        if configuration.isOn { Text("✓").font(.dot(13)).foregroundStyle(p.bg) }
                    }
                    .frame(width: 16, height: 16)
                configuration.label
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

/// One line of a list with a mark, a name and a state; what it opens to sits under the name.
struct StateRow<State: View, Opened: View>: View {
    let mark: String
    let name: String
    var isOpen = false
    @ViewBuilder var state: State
    @ViewBuilder var opened: Opened

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(mark).frame(width: 14)
                Text(name).frame(maxWidth: .infinity, alignment: .leading)
                state
            }
            .font(.dot(15))
            .accessibilityElement(children: .combine)
            if isOpen {
                VStack(alignment: .leading, spacing: 8) { opened }.padding(.leading, 24)
            }
        }
    }
}
