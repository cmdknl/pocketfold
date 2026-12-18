import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @AppStorage("theme") private var themeRaw = ThemeChoice.greyBrick.rawValue

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Text("SETTINGS").font(.dot(20))
                Spacer()
                Button("CLOSE") { dismiss() }
                    .font(.dot(14))
                    .frame(minWidth: 64, minHeight: 44)
                    .buttonStyle(PressStyle())
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("THEME").font(.dot(12)).foregroundStyle(p.muted)
                VStack(spacing: 0) {
                    ForEach(ThemeChoice.allCases) { theme in
                        Button { themeRaw = theme.rawValue } label: {
                            HStack(spacing: 10) {
                                Text("▶\u{FE0E}").foregroundStyle(themeRaw == theme.rawValue ? p.fg : .clear)
                                Text(theme.name)
                                Spacer()
                                Swatch(palette: theme.palette(theme.forcedScheme ?? scheme))
                            }
                            .font(.dot(16))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 52)
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityAddTraits(themeRaw == theme.rawValue ? .isSelected : [])
                    }
                }
                .padding(.vertical, 4)
                .doubleBorder()
                Text("Grey brick follows the system appearance. The others are dark only.")
                    .font(.dot(12))
                    .foregroundStyle(p.muted)
            }

            if app.splitLayout { overviewSection }

            ComputersSection()

            Text("Pocket \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                .font(.dot(12))
                .foregroundStyle(p.muted)
        }
        .foregroundStyle(p.fg)
        .padding(18)
        }
        .background(p.bg)
    }
}

extension SettingsView {
    /// iPad, two columns: which overviews sit on the header switch.
    private var overviewSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("OVERVIEW").font(.dot(12)).foregroundStyle(p.muted)
            VStack(spacing: 0) {
                ForEach(OverviewKind.allCases, id: \.self) { kind in
                    let on = app.overviews.contains(kind)
                    let last = on && app.overviews.count == 1
                    Button { app.setOverview(kind, on: !on) } label: {
                        HStack(spacing: 10) {
                            Text(on ? "■" : "□").frame(width: 16)
                            Text(kind.rawValue.capitalized).frame(width: 90, alignment: .leading)
                            Text(kind.detail).font(.mono(12)).foregroundStyle(p.muted)
                            Spacer()
                        }
                        .font(.dot(16))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 52)
                    }
                    .buttonStyle(PressStyle())
                    .disabled(last)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityHint(last ? "At least one overview stays on" : "")
                }
            }
            .padding(.vertical, 4)
            .doubleBorder()
            Text("Each one ticked is a stop on the header switch, in this order. At least one stays ticked.")
                .font(.dot(12))
                .foregroundStyle(p.muted)
        }
    }
}

private struct Swatch: View {
    let palette: Palette

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array([palette.bg, palette.panel, palette.fg, palette.acc].enumerated()), id: \.offset) { _, c in
                c.frame(width: 14, height: 20)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(palette.border, lineWidth: 1) }
        .accessibilityHidden(true)
    }
}
