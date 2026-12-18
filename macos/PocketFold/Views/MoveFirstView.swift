import SwiftUI

/// Instead of setup, for a copy of Pocket that hasn't been moved to a lasting place (`Place`).
struct MoveFirstView: View {
    @Environment(\.palette) private var p
    let quit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("POCKET FOR MAC").font(.dot(12)).foregroundStyle(p.muted).frame(height: 20)
            HStack(alignment: .bottom) {
                Heading(text: "MOVE POCKET FIRST")
                Spacer()
                Sheep()
            }
            Text("Move Pocket to your Applications folder, then open it again. Pocket's server runs from where the app is.")
                .font(.dot(16)).lineSpacing(4).wrapping()
            Spacer()
            PrimaryButton(title: "QUIT", action: quit)
        }
        .padding(.horizontal, 32)
        .padding(.top, 12)
        .padding(.bottom, 28)
        .frame(width: SetupView.size.width, height: 340)
        .foregroundStyle(p.fg)
        .background(p.bg)
    }
}
