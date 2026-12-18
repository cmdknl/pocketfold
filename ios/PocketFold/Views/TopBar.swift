import SwiftUI

/// iPad, regular width: one header across the screen. POCKET on the left, the MENU ◀▶ overview
/// switch in the middle, the link and settings on the right.
struct TopBar: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p

    var body: some View {
        @Bindable var app = app
        ZStack {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("POCKET").font(.dot(26)).tracking(2)
                Text("ポケット").font(.dot(12)).foregroundStyle(p.muted)
                Spacer()
                LinkIndicator()
                Button { app.showingSettings = true } label: {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 18, weight: .bold))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Settings")
            }
            if app.overviews.count == 1 {
                SlideSwitch(on: $app.showOverview, off: "MENU", onLabel: app.overviews[0].label)
            } else {
                StopSwitch(labels: app.stops.map { $0?.label ?? "MENU" },
                           index: app.stops.firstIndex(of: app.overviewStop) ?? 0) { i in
                    withAnimation(.snappy(duration: 0.3)) { app.overviewStop = app.stops[i] }
                }
            }
        }
        .foregroundStyle(p.fg)
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(p.rule).frame(height: 2) }
        .sheet(isPresented: $app.showingSettings) { SettingsView().pairingSheet(.settings) }
    }
}

/// A hardware-style slide switch, like the power switch on a handheld.
struct SlideSwitch: View {
    @Environment(\.palette) private var p
    @Binding var on: Bool
    let off: String
    let onLabel: String
    /// The phone header's smaller version.
    var compact = false

    var body: some View {
        Button { withAnimation(.snappy(duration: 0.25)) { on.toggle() } } label: {
            HStack(spacing: 10) {
                Text(off).foregroundStyle(on ? p.muted : p.fg)
                ZStack(alignment: on ? .trailing : .leading) {
                    RoundedRectangle(cornerRadius: 3).fill(p.panel)
                    knob.padding(.horizontal, compact ? 3 : 4)
                }
                .frame(width: compact ? 44 : 62, height: compact ? 20 : 26)
                .doubleBorder()
                Text(onLabel).foregroundStyle(on ? p.fg : p.muted)
            }
            .font(.dot(compact ? 11 : 13))
            .tracking(compact ? 0.8 : 1.3)
            .frame(minHeight: 44)
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Overview")
        .accessibilityValue(on ? onLabel.capitalized : off.capitalized)
        .accessibilityAddTraits(.isToggle)
        .accessibilityHint("Two-finger swipe also switches")
    }

    private var knob: some View {
        RoundedRectangle(cornerRadius: 1)
            .fill(p.fg)
            .frame(width: compact ? 18 : 26, height: compact ? 8 : 12)
            .overlay {
                HStack(spacing: compact ? 3 : 4) {
                    Rectangle().fill(p.bg).frame(width: 2)
                    Rectangle().fill(p.bg).frame(width: 2)
                }
                .padding(.vertical, compact ? 2 : 3)
            }
    }
}

/// The switch with three or four positions: labels in a row, one long track under them, the knob
/// under the active label. Tap a label to go there.
struct StopSwitch: View {
    @Environment(\.palette) private var p
    let labels: [String]
    let index: Int
    let select: (Int) -> Void

    private let cell: CGFloat = 86

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3).fill(p.panel)
                RoundedRectangle(cornerRadius: 1)
                    .fill(p.fg)
                    .frame(width: 30, height: 8)
                    .overlay {
                        HStack(spacing: 4) {
                            Rectangle().fill(p.bg).frame(width: 2)
                            Rectangle().fill(p.bg).frame(width: 2)
                        }
                        .padding(.vertical, 2)
                    }
                    .offset(x: CGFloat(index) * cell + (cell - 30) / 2)
            }
            .frame(width: cell * CGFloat(labels.count), height: 18)
            .doubleBorder()
            HStack(spacing: 0) {
                ForEach(Array(labels.enumerated()), id: \.offset) { i, label in
                    Button { select(i) } label: {
                        Text(label)
                            .font(.dot(12))
                            .tracking(1.2)
                            .foregroundStyle(i == index ? p.fg : p.muted)
                            .frame(width: cell, height: 44, alignment: .top)
                            .padding(.top, 2)
                    }
                    .buttonStyle(PressStyle())
                }
            }
        }
        .frame(height: 46)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("View")
        .accessibilityValue(labels[index].capitalized)
        .accessibilityHint("Swipe up or down to switch. A two-finger swipe also switches.")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: select(min(labels.count - 1, index + 1))
            case .decrement: select(max(0, index - 1))
            @unknown default: break
            }
        }
    }
}

/// A two-finger swipe. Recognised alongside scrolling, so lists keep working.
struct TwoFingerSwipe: UIGestureRecognizerRepresentable {
    let direction: UISwipeGestureRecognizer.Direction
    let action: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UISwipeGestureRecognizer {
        let g = UISwipeGestureRecognizer()
        g.direction = direction
        g.numberOfTouchesRequired = 2
        g.delegate = context.coordinator
        return g
    }

    func handleUIGestureRecognizerAction(_ recognizer: UISwipeGestureRecognizer, context: Context) {
        if recognizer.state == .ended { action() }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
}
