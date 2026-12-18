import SwiftUI

extension View {
    /// The pairing question, presented from this layer when it is the topmost (`AppModel.pairingLayer`):
    /// a link that arrives while Settings or New quest is open shows over it instead of being lost.
    func pairingSheet(_ layer: AppModel.SheetLayer) -> some View {
        modifier(PairingSheetHost(layer: layer))
    }
}

private struct PairingSheetHost: ViewModifier {
    @Environment(AppModel.self) private var app
    let layer: AppModel.SheetLayer

    func body(content: Content) -> some View {
        content.sheet(item: Binding(
            get: { app.pairingLayer == layer ? app.pairing : nil },
            set: { app.pairing = $0 }
        )) { PairingSheet(pairing: $0) }
    }
}

/// Asks before a pairing link adds a computer: "Add mybox?" with the full host, Add and Cancel. A
/// link can come from anywhere, so nothing happens until Add. Add does what CONNECT does: check that
/// the host answers, then add it next to the others, or explain why not.
struct PairingSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    let pairing: Pairing
    @State private var checking = false
    @State private var failure: ConnectFailure?
    @State private var detent = PresentationDetent.medium

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 18) {
            switch pairing {
            case .add(let config, let name):
                if app.isAdded(config.host) {
                    message(title: "\(app.name(ofHost: config.host)) is already added.", host: config.host)
                    Spacer(minLength: 0)
                    primary("OK") { dismiss() }
                } else {
                    confirm(config, name: name)
                }
            case .problem(let problem):
                message(title: "Can't use this link.", host: nil)
                Text(problem.message).font(.dot(15)).foregroundStyle(p.muted)
                Spacer(minLength: 0)
                primary("OK") { dismiss() }
            }
        }
        .foregroundStyle(p.fg)
        .padding(.horizontal, 20)
        .padding(.top, 28)
        .padding(.bottom, 20)
        .frame(maxWidth: readableWidth, alignment: .topLeading)
        .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(p.bg)
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(checking)
    }

    @ViewBuilder
    private func confirm(_ config: ServerConfig, name: String?) -> some View {
        // During the demo: no "next to DEMO"; adding ends it.
        let others = app.hosts.filter { !$0.config.isDemo }.map(\.name)
        message(title: PairingText.question(name ?? config.shortName, others: others), host: config.host)
        if app.isDemo {
            Text("This ends the demo.").font(.dot(15))
        }
        Text("Only add a computer you know: a link can come from anywhere.")
            .font(.dot(13)).foregroundStyle(p.muted)
        switch failure {
        case .trouble(let trouble, let host, let name):
            // "It doesn't connect", as on the guide's step 4.
            TroubleView(trouble: trouble, host: host, name: name).padding(.top, 8)
        case .text(let title, let detail, let link):
            ProblemBox(title: title, detail: detail, tailscaleLink: link)
        case nil:
            EmptyView()
        }
        Spacer(minLength: 0)
        HStack(spacing: 12) {
            Button { dismiss() } label: {
                Text("CANCEL")
                    .font(.dot(17))
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(p.border, lineWidth: 2) }
            }
            .buttonStyle(PressStyle())
            .disabled(checking)
            primary(checking ? "CONNECTING…" : failure == nil ? "ADD ▶\u{FE0E}" : "TRY AGAIN ▶\u{FE0E}") {
                add(config, name: name)
            }
                .disabled(checking)
        }
    }

    private func message(title: String, host: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.dot(24)).fixedSize(horizontal: false, vertical: true)
            if let host {
                Text(host).font(.mono(15, relativeTo: .body)).foregroundStyle(p.muted).textSelection(.enabled)
            }
        }
    }

    private func primary(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.dot(17))
                .frame(maxWidth: .infinity, minHeight: 56)
                .foregroundStyle(p.bg)
                .background(p.fg, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(PressStyle())
    }

    private func add(_ config: ServerConfig, name: String?) {
        checking = true
        Task {
            defer { checking = false }
            if let e = await app.checkAndAdd(config, linkName: name) {
                failure = ConnectFailure(e, host: config.host, name: name)
                if case .trouble = failure { detent = .large }
            } else {
                app.pairing = nil
            }
        }
    }
}
