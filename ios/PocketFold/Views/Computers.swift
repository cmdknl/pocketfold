import SwiftUI

// More than one computer (docs/design.md section 16): the COMPUTER picker for New session and
// New quest, the link list behind the header's LINK, and Settings ▸ Computers.

/// COMPUTER, above PROJECT, when there are two or more: rows like the project rows. An offline
/// computer is listed, muted, and can't be picked.
struct ComputerBox: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p
    @Binding var selection: String?
    var disabled = false
    /// Why a live computer can't be picked here anyway (New quest: "no quests"), or nil.
    var unavailable: (HostModel) -> String? = { _ in nil }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(app.hosts, id: \.config.host) { host in
                row(host, isLast: host === app.hosts.last)
            }
        }
        .padding(.top, 8)
        .doubleBorder()
        .boxTag("COMPUTER")
    }

    private func row(_ host: HostModel, isLast: Bool) -> some View {
        let selected = selection == host.config.host
        let reason = app.canStart(on: host)
            ? unavailable(host) : (host.unreachable ? "offline" : "connecting…")
        let usable = reason == nil
        return Button { selection = host.config.host } label: {
            HStack(spacing: 8) {
                Text("▶\u{FE0E}").font(.dot(16)).foregroundStyle(selected ? p.fg : .clear).frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(host.name).font(.dot(16)).lineLimit(1)
                    Text(host.config.host).font(.mono(11, relativeTo: .caption)).foregroundStyle(p.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                if let reason {
                    Text(reason).font(.dot(12)).foregroundStyle(p.muted)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 56)
            .background(selected ? p.sel : .clear)
            .opacity(usable ? 1 : 0.5)
        }
        .buttonStyle(PressStyle())
        .disabled(disabled || !usable)
        .overlay(alignment: .bottom) {
            if !isLast { Rectangle().fill(p.rule).frame(height: 1).padding(.horizontal, 8) }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The computer to preselect: the only one, or the only one that can be started on.
    static func preselect(_ app: AppModel, unavailable: (HostModel) -> String? = { _ in nil }) -> String? {
        if app.hosts.count == 1 { return app.hosts[0].config.host }
        let usable = app.hosts.filter { app.canStart(on: $0) && unavailable($0) == nil }
        return usable.count == 1 ? usable[0].config.host : nil
    }
}

/// Behind the header's link state: each computer, its square and its state.
struct LinkList: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("COMPUTERS").font(.dot(12)).foregroundStyle(p.muted)
            ForEach(app.hosts, id: \.config.host) { host in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    LinkSquare(on: host.link == .live)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(host.name).font(.dot(16)).foregroundStyle(p.fg)
                        Text(ComputerState.text(host.link, lastUpdated: host.lastUpdated))
                            .font(.dot(12)).foregroundStyle(p.muted)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(18)
        .frame(minWidth: 240, alignment: .leading)
        .background(p.bg)
    }
}

struct LinkSquare: View {
    @Environment(\.palette) private var p
    let on: Bool

    var body: some View {
        Rectangle()
            .fill(on ? p.fg : .clear)
            .overlay { Rectangle().strokeBorder(p.fg, lineWidth: 1.5) }
            .frame(width: 8, height: 8)
    }
}

/// Settings ▸ Computers: name, host and state per computer, RENAME and FORGET, + Add computer.
struct ComputersSection: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p
    @State private var renaming: HostModel?
    @State private var newName = ""
    @State private var forgetting: HostModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("COMPUTERS").font(.dot(12)).foregroundStyle(p.muted)
            VStack(spacing: 0) {
                ForEach(app.hosts, id: \.config.host) { host in
                    row(host, isLast: host === app.hosts.last)
                }
            }
            .padding(.vertical, 4)
            .doubleBorder()
            // The demo never sits next to a real computer: END DEMO first.
            if !app.isDemo {
            Button { app.addComputer() } label: {
                Text("+ Add computer")
                    .font(.dot(15))
                    .foregroundStyle(p.muted)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .overlay {
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(p.border, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                    }
            }
            .buttonStyle(PressStyle())
            .padding(.top, 4)
            }
        }
        .alert("Rename \(renaming?.name ?? "")", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(renaming.map { HostModel.name(rename: nil, info: $0.info?.name ?? $0.entry.infoName, link: $0.entry.linkName, config: $0.config) } ?? "",
                      text: $newName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Rename") { if let host = renaming { app.rename(host, to: newName) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("On this phone only. Leave it empty for the computer's own name.")
        }
        .confirmationDialog("Forget \(forgetting?.name ?? "")?",
                            isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
                            titleVisibility: .visible, presenting: forgetting) { host in
            Button("Forget \(host.name)", role: .destructive) { app.forget(host) }
            Button("Keep it", role: .cancel) {}
        } message: { _ in
            Text(app.hosts.count == 1
                 ? "Nothing changes on the computer. Pocket goes back to setup."
                 : "Nothing changes on the computer.")
        }
    }

    @ViewBuilder
    private func row(_ host: HostModel, isLast: Bool) -> some View {
        if host.config.isDemo { demoRow(host, isLast: isLast) } else { computerRow(host, isLast: isLast) }
    }

    /// A demo computer: its name and "DEMO · not a real computer", no host, no rename or forget,
    /// only END DEMO, which ends the whole demo.
    private func demoRow(_ host: HostModel, isLast: Bool) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(host.name).font(.dot(16)).lineLimit(1)
                Text("DEMO · not a real computer").font(.dot(12)).foregroundStyle(p.muted).lineLimit(1)
            }
            Spacer(minLength: 4)
            smallButton("END DEMO") { app.endDemo() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
            if !isLast { Rectangle().fill(p.rule).frame(height: 1).padding(.horizontal, 8) }
        }
    }

    private func computerRow(_ host: HostModel, isLast: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            LinkSquare(on: host.link == .live).padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                Text(host.name).font(.dot(16)).lineLimit(1)
                Text(host.config.host).font(.mono(12, relativeTo: .caption)).foregroundStyle(p.muted).lineLimit(1)
                Text(stateLine(host)).font(.dot(12)).foregroundStyle(p.muted)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 0) {
                smallButton("RENAME") {
                    newName = host.entry.rename ?? ""
                    renaming = host
                }
                smallButton("FORGET") { forgetting = host }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
            if !isLast { Rectangle().fill(p.rule).frame(height: 1).padding(.horizontal, 8) }
        }
        .accessibilityElement(children: .contain)
    }

    private func stateLine(_ host: HostModel) -> String {
        let state = ComputerState.text(host.link, lastUpdated: host.lastUpdated)
        if let version = host.info?.version { return "\(state) · \(version)" }
        return host.infoMissing ? "\(state) · older backend" : state
    }

    private func smallButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .font(.dot(12))
            .foregroundStyle(p.muted)
            .frame(minWidth: 64, minHeight: 40, alignment: .trailing)
            .buttonStyle(PressStyle())
    }
}

/// Where you'd send something (chat, Answer, New session, New quest) while its computer is down:
/// muted, like the offline box on home. Goes away by itself when the computer answers again.
struct UnreachableBar: View {
    @Environment(\.palette) private var p
    let host: HostModel

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(ComputerState.unreachable(host.name, lastUpdated: host.lastUpdated))
                .font(.dot(14))
            Text(ComputerState.unreachableDetail)
                .font(.dot(12))
                .foregroundStyle(p.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .doubleBorder()
        .accessibilityElement(children: .combine)
    }
}

/// Under a total that leaves a computer out: `without macbook (can't be reached)`. Muted, so a
/// partial total never passes for the whole. Only with two or more computers.
struct StatsWithoutLine: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p
    var size: CGFloat = 11

    var body: some View {
        if app.labelsComputers, let line = app.combinedStats.withoutLine {
            Text(line)
                .font(.mono(size))
                .foregroundStyle(p.muted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
