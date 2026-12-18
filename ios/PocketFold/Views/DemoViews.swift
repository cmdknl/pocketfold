import SwiftUI

// The built-in demo's own pieces (docs/design.md section 19): the box at the top of Home and the
// DEMO badge in the header. Both say plainly that nothing here is real or connected.

/// Home's box tagged DEMO, above everything else while the demo runs.
struct DemoBox: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Made-up sessions on two made-up computers. Nothing is sent anywhere.")
                .font(.dot(15))
                .fixedSize(horizontal: false, vertical: true)
            Button { app.endDemo() } label: {
                Text("END DEMO ▸").underline().font(.dot(14))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityHint("Leaves the demo and goes back to the first screen")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.top, 18)
        .padding(.bottom, 4)
        .doubleBorder()
        .boxTag("DEMO")
        .padding(.bottom, 26)
    }
}

/// The header's DEMO, in place of LINK: inverted, like a state that needs no answer, and with no
/// link square, since nothing is connected.
struct DemoBadge: View {
    @Environment(\.palette) private var p

    var body: some View {
        Text("DEMO")
            .font(.dot(13, relativeTo: .caption))
            .tracking(0.6)
            .foregroundStyle(p.bg)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(p.fg, in: RoundedRectangle(cornerRadius: 2))
    }
}
