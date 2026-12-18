import SwiftUI

/// Answering a waiting prompt: pick an option (moves the cursor), then press A to send it.
/// Nothing is preselected, so a stray tap can't send anything.
struct AnswerView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p
    @State private var model: AnswerModel
    @State private var showScreen = false
    @State private var sentCount = 0

    init(agentID: String) {
        _model = State(initialValue: AnswerModel(agentID: agentID))
    }

    private var agent: Agent? { app.agent(model.agentID) }
    /// The answer goes to the session's own computer.
    private var client: APIClient? { app.client(for: model.agentID) }
    /// Its computer, while that can't be reached: the bar shows and SEND is off. Your pick stays.
    private var down: HostModel? { app.unreachableHost(for: model.agentID) }

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: app.membership(model.agentID)?.title ?? agent?.title ?? "Session",
                         project: agent?.headerSubtitle(computer: app.computerLabel(model.agentID)) ?? "", onBack: { app.back() },
                         badge: agent?.project) {
                Button("CHAT") { openChat() }
                    .font(.dot(13))
                    .foregroundStyle(p.muted)
                    .frame(minWidth: 52, minHeight: 44)
                    .buttonStyle(PressStyle())
            }
            content
        }
        .foregroundStyle(p.fg)
        .task(id: "\(String(describing: agent?.status)) \(down == nil)") {
            // Also when its computer is back: the prompt may have moved on meanwhile.
            if down != nil, model.pending != nil { return }
            if let client { await model.load(client) }
        }
        .sensoryFeedback(.selection, trigger: model.selection)
        .sensoryFeedback(.impact(weight: .heavy), trigger: sentCount)
    }

    @ViewBuilder
    private var content: some View {
        if model.gone {
            StateMessage(title: "This prompt is no longer waiting.", detail: "It was answered or moved on.", action: ("BACK", { app.back() }))
            Spacer()
        } else if let pending = model.pending {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    request(pending)
                    if let notice = model.notice {
                        Text(notice)
                            .font(.dot(15))
                            .foregroundStyle(p.bg)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(p.fg, in: RoundedRectangle(cornerRadius: 4))
                    }
                    menu(pending)
                }
                .padding(.horizontal, 12)
                .padding(.top, 22)
                .readableColumn()
            }
            if let down {
                UnreachableBar(host: down)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .readableColumn()
            }
            controls(pending)
                .readableColumn()
        } else if let error = model.error, let host = client?.config.host {
            let e = error.explanation(host: host, name: app.name(ofHost: host))
            StateMessage(title: e.title, detail: e.detail, action: ("RETRY", {
                Task { if let client { await model.load(client) } }
            }))
            Spacer()
        } else {
            Spacer()
            Text("Loading…").font(.dot(15)).foregroundStyle(p.muted)
            Spacer()
        }
    }

    private func request(_ pending: Pending) -> some View {
        let request = PendingSummary.request(pending)
        return VStack(alignment: .leading, spacing: 6) {
            if let label = request.label {
                Text(label).font(.dot(15)).foregroundStyle(p.muted)
            }
            ForEach(Array(request.lines.enumerated()), id: \.offset) { _, line in
                Text(line).font(.mono(15, semibold: true)).foregroundStyle(p.hi)
            }
            Button(showScreen ? "Hide screen text" : "Show full screen text") { showScreen.toggle() }
                .font(.dot(13))
                .underline()
                .frame(minHeight: 44)
                .buttonStyle(PressStyle())
            if showScreen {
                Text(pending.screen)
                    .font(.mono(11.5))
                    .foregroundStyle(p.muted)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.top, 16)
        .padding(.bottom, 4)
        .doubleBorder()
        .namePlate("\(app.membership(model.agentID)?.role ?? "CLAUDE") ASKS")
    }

    private func menu(_ pending: Pending) -> some View {
        VStack(spacing: 0) {
            if pending.options.isEmpty {
                optionRow(.dismiss, text: "Dismiss prompt (Esc)", isLast: true)
            } else {
                ForEach(pending.options) { option in
                    optionRow(.option(option.number), text: "\(option.number). \(option.label)",
                              isLast: option.id == pending.options.last?.id,
                              disabledNote: PendingSummary.needsTyping(option.label) ? "Needs typing in the terminal" : nil)
                }
            }
        }
        .padding(.top, 8)
        .doubleBorder()
        .boxTag("YOUR ANSWER")
    }

    private func optionRow(_ answer: Answer, text: String, isLast: Bool, disabledNote: String? = nil) -> some View {
        let selected = model.selection == answer
        return Button { model.selection = answer } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("▶\u{FE0E}").font(.dot(16)).foregroundStyle(selected ? p.acc : .clear).frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(text).font(.dot(16)).multilineTextAlignment(.leading)
                    if let disabledNote {
                        Text(disabledNote).font(.dot(12)).foregroundStyle(p.muted)
                    }
                }
                .opacity(disabledNote == nil ? 1 : 0.5)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 14)
            .frame(minHeight: 56)
            .background(selected ? p.sel : .clear)
        }
        .buttonStyle(PressStyle())
        .disabled(disabledNote != nil)
        .overlay(alignment: .bottom) {
            if !isLast { Rectangle().fill(p.rule).frame(height: 1).padding(.horizontal, 8) }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func controls(_ pending: Pending) -> some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(spacing: 4) {
                Button { app.back() } label: {
                    Text("B").font(.dot(22))
                        .frame(width: 64, height: 64)
                        .background(p.panel, in: Circle())
                        .overlay { Circle().strokeBorder(p.border, lineWidth: 3) }
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Cancel")
                Text("CANCEL").font(.dot(11)).foregroundStyle(p.muted)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 2) {
                Text(model.selection == nil ? "Pick an answer" : down != nil ? "Send when it's back" : "Send").font(.dot(13)).foregroundStyle(p.muted)
                if let label = selectedLabel(pending) {
                    Text(label).font(.dot(15)).lineLimit(2).multilineTextAlignment(.trailing)
                }
            }
            VStack(spacing: 4) {
                Button(action: send) {
                    Text(model.sending ? "…" : "A").font(.dot(32))
                        .foregroundStyle(p.onAcc)
                        .frame(width: 88, height: 88)
                        .background(model.selection == nil || down != nil ? p.rule : p.acc, in: Circle())
                        .overlay { Circle().strokeBorder(p.onAcc, lineWidth: 2).padding(4) }
                }
                .buttonStyle(PressStyle())
                .disabled(model.selection == nil || model.sending || down != nil)
                .accessibilityLabel("Send answer")
                Text("SEND").font(.dot(11)).foregroundStyle(p.muted)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 12)
    }

    private func selectedLabel(_ pending: Pending) -> String? {
        switch model.selection {
        case .option(let n): pending.options.first { $0.number == n }.map { "\($0.number). \($0.label)" }
        case .dismiss: "Dismiss prompt"
        case nil: nil
        }
    }

    private func send() {
        guard let client else { return }
        Task {
            if await model.send(client) {
                sentCount += 1
                app.didAnswer(model.agentID)
            }
        }
    }

    private func openChat() {
        if app.path.count >= 2, case .session(let id) = app.path[app.path.count - 2], id == model.agentID {
            app.back()
        } else {
            app.path.append(.session(model.agentID))
        }
    }
}
