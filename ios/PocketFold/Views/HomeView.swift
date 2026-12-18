import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p

    var body: some View {
        VStack(spacing: 0) {
            // In two columns the full-width top bar carries these.
            if !app.splitLayout { PhoneHeader() }
            content
        }
        .foregroundStyle(p.fg)
        .safeAreaInset(edge: .bottom) {
            if let first = app.waiting.first {
                AnswerNextButton(count: app.waiting.count) { app.answerNext() }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .id(first.id)
            }
        }
    }

    private var canStart: Bool { app.canStartSessions }

    @ViewBuilder
    private var content: some View {
        if !app.hasLoaded {
            // No computer has answered yet. With several, the first one that failed is named.
            if let failed = app.firstFailure, let error = failed.lastError {
                let e = error.explanation(host: failed.config.host, name: failed.name)
                StateMessage(title: e.title, detail: e.detail, action: ("RETRY", { Task { await app.refresh() } }),
                             tailscaleLink: error.isUnreachable)
                Spacer()
            } else {
                Spacer()
                Text("Connecting…").font(.dot(15)).foregroundStyle(p.muted)
                Spacer()
            }
        } else if app.agents.isEmpty {
            if canStart {
                StateMessage(title: "No Claude sessions yet.", detail: app.noSessionsDetail(canStartHere: true),
                             action: ("+ NEW SESSION", { app.newSession() }))
            } else {
                StateMessage(title: "No Claude sessions yet.", detail: app.noSessionsDetail(canStartHere: false))
            }
            Spacer()
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // One box per computer that is offline; the others keep updating.
                    ForEach(app.offlineHosts, id: \.config.host) { OfflineBanner(host: $0) }
                    if app.isDemo { DemoBox() }
                    StatusPanel(sections: app.sections)
                        .padding(.bottom, 26)
                    // Quests sit above the groups; their members don't appear there again.
                    ForEach(app.questBoxes) { box in
                        QuestBoxView(box: box)
                            .opacity(app.isDimmed(box.quest.id) ? 0.5 : 1)
                            .padding(.bottom, 26)
                    }
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        // Non-lazy on purpose: rows in a lazy stack went stale when a session
                        // moved between groups. Session counts are small.
                        let usual = HomeSections.usualMode(app.agents)
                        VStack(alignment: .leading, spacing: 26) {
                            ForEach(app.looseSections) { section in
                                MenuBox(section: section) {
                                    ForEach(section.agents) { agent in
                                        AgentRow(agent: agent, pending: app.pendings[agent.id], now: context.date,
                                                 usualMode: usual, isLast: agent.id == section.agents.last?.id,
                                                 selected: app.openAgentID == agent.id,
                                                 computer: app.computerLabel(agent.id)) {
                                            app.open(agent)
                                        }
                                        // One computer of several offline: its rows dim.
                                        .opacity(app.isDimmed(agent.id) && !app.allOffline ? 0.5 : 1)
                                    }
                                }
                            }
                        }
                    }
                    // Every computer offline: the whole list dims, as it always has.
                    .opacity(app.allOffline ? 0.5 : 1)
                    if canStart {
                        HStack(spacing: 10) {
                            NewSessionRow { app.newSession() }
                            if app.questsSupported {
                                NewQuestRow { app.newQuest() }
                            }
                        }
                        .padding(.top, 22)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 12)
            }
            .refreshable { await app.refresh() }
        }
    }
}

/// The panel above the list: counts per state and the sheep.
struct StatusPanel: View {
    @Environment(\.palette) private var p
    let sections: [HomeSection]

    var body: some View {
        let waiting = count(.waiting), working = count(.working), ready = count(.ready)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom, spacing: 18) {
                counter(waiting, "WAIT", color: waiting > 0 ? p.acc : p.muted)
                counter(working, "WORK", color: working > 0 ? p.fg : p.muted)
                counter(ready, "READY", color: ready > 0 ? p.fg : p.muted)
                Spacer(minLength: 0)
                Sheep(mood: SheepMood(waiting: waiting, working: working))
            }
            Rectangle()
                .stroke(p.rule, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .frame(height: 1)
            Text(message(waiting: waiting, working: working))
                .font(.dot(13))
                .foregroundStyle(waiting > 0 ? p.acc : p.muted)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .doubleBorder()
        .accessibilityElement(children: .combine)
    }

    private func count(_ group: HomeGroup) -> Int {
        sections.first { $0.group == group }?.agents.count ?? 0
    }

    private func counter(_ n: Int, _ label: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(n)").font(.dot(34)).foregroundStyle(color)
            Text(label).font(.dot(11)).tracking(1).foregroundStyle(p.muted)
        }
        .accessibilityElement(children: .combine)
    }

    private func message(waiting: Int, working: Int) -> String {
        if waiting > 0 { return waiting == 1 ? "1 session needs you." : "\(waiting) sessions need you." }
        if working > 0 { return "Working. Nothing needs you." }
        return "All quiet. Nothing needs you."
    }
}

/// One RPG menu per group: a double-bordered box with the group name on its top border.
private struct MenuBox<Rows: View>: View {
    @Environment(\.palette) private var p
    let section: HomeSection
    @ViewBuilder var rows: Rows

    var body: some View {
        let waiting = section.group == .waiting
        VStack(spacing: 0) { rows }
            .padding(.vertical, 8)
            .padding(.horizontal, 6)
            .doubleBorder(color: waiting ? p.acc : nil)
            .overlay(alignment: .topLeading) {
                Text("\(section.group.label) \(section.agents.count)")
                    .font(.dot(12, relativeTo: .caption))
                    .foregroundStyle(waiting ? p.acc : p.muted)
                    .padding(.horizontal, 6)
                    .background(p.bg)
                    .offset(x: 10, y: -9)
                    .accessibilityAddTraits(.isHeader)
            }
    }
}

private struct AgentRow: View {
    @Environment(\.palette) private var p
    let agent: Agent
    let pending: Pending?
    let now: Date
    let usualMode: PermissionMode?
    let isLast: Bool
    /// Open in the iPad's right column.
    var selected = false
    /// The computer's name, with two or more computers.
    var computer: String? = nil
    let action: () -> Void

    var body: some View {
        let waiting = agent.status == .blocked
        let dim = HomeGroup.of(agent) == .other
        Button(action: action) {
            HStack(spacing: 12) {
                ProjectBadge(project: agent.project, mark: agent.statusMark, onAccent: waiting)
                VStack(alignment: .leading, spacing: 3) {
                    Text(agent.title).font(.dot(16)).lineLimit(1)
                    HStack(spacing: 6) {
                        subtitleLine
                            .font(.mono(12, relativeTo: .caption))
                            .foregroundStyle(waiting ? p.accMuted : p.muted)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(subtitle)
                        if let tag = modeTag {
                            Text(tag.uppercased())
                                .font(.dot(10, relativeTo: .caption2))
                                .padding(.horizontal, 4)
                                .foregroundStyle(waiting ? p.onAcc : p.fg)
                                .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(waiting ? p.onAcc : p.border, lineWidth: 1) }
                                .fixedSize()
                        }
                    }
                }
                // The text takes the room before the gap does, so nothing is cut while there's space.
                .layoutPriority(1)
                Spacer(minLength: 8)
                Text(Age.short(since: agent.lastActivity, now: now))
                    .font(.dot(13, relativeTo: .caption))
                    .foregroundStyle(waiting ? p.accMuted : p.muted)
                    .fixedSize()
            }
            .foregroundStyle(waiting ? p.onAcc : p.fg)
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .frame(minHeight: 64)
            .background(waiting ? p.acc : selected ? p.sel : .clear, in: RoundedRectangle(cornerRadius: 4))
            .overlay {
                if selected { RoundedRectangle(cornerRadius: 4).strokeBorder(waiting ? p.onAcc : p.fg, lineWidth: 2) }
            }
            .opacity(dim ? 0.6 : 1)
        }
        .buttonStyle(MenuRowStyle(selected: selected))
        .overlay(alignment: .bottom) {
            if !isLast && !waiting { Rectangle().fill(p.rule).frame(height: 1).padding(.horizontal, 6) }
        }
        .padding(.bottom, waiting && !isLast ? 6 : 0)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(waiting ? "Opens the prompt" : "Opens the chat")
    }

    /// For a mode other than the one most sessions are in, and always for an unknown mode: that
    /// may be a session that skips all permission checks.
    private var modeTag: String? {
        guard let mode = agent.permissionMode, mode == .unknown || mode != usualMode else { return nil }
        return mode.label
    }

    /// Project, computer and state. A long project or worktree name gives way first, cut in the
    /// middle; the computer's name stays whole, since it is what tells two sessions apart.
    @ViewBuilder private var subtitleLine: some View {
        if let computer {
            HStack(spacing: 0) {
                Text(agent.place).lineLimit(1).truncationMode(.middle)
                Text(" · \(computer)").lineLimit(1).layoutPriority(2)
                Text(" · \(state)").lineLimit(1).layoutPriority(1)
            }
        } else {
            Text(subtitle).lineLimit(1).truncationMode(.middle)
        }
    }

    private var subtitle: String {
        let place = computer.map { "\(agent.place) · \($0)" } ?? agent.place
        return "\(place) · \(state)"
    }

    private var state: String {
        switch agent.status {
        case .blocked: pending.flatMap(PendingSummary.headline) ?? "needs you"
        case .working: "working"
        case .idle, .done: agent.hasTranscript ? "ready" : "no history"
        case .unknown: "unknown"
        }
    }
}

/// A menu row: the ▶ cursor appears on the row while it's pressed, and stays on the row that is
/// open in the iPad's right column.
private struct MenuRowStyle: ButtonStyle {
    @Environment(\.palette) private var p
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? p.sel : .clear, in: RoundedRectangle(cornerRadius: 4))
            .overlay(alignment: .leading) {
                if configuration.isPressed || selected {
                    Text("▶\u{FE0E}").font(.dot(12)).foregroundStyle(p.fg).offset(x: -8)
                }
            }
            .contentShape(Rectangle())
    }
}

/// Quiet, dashed: starting a session is occasional, so it sits below the list.
private struct NewSessionRow: View {
    @Environment(\.palette) private var p
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("+ New session")
                .font(.dot(16))
                .foregroundStyle(p.muted)
                .frame(maxWidth: .infinity, minHeight: 56)
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(p.border, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                }
        }
        .buttonStyle(PressStyle())
    }
}

private struct AnswerNextButton: View {
    @Environment(\.palette) private var p
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text("▶\u{FE0E} Answer next").font(.dot(18))
                Text("\(count) waiting")
                    .font(.dot(14))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .foregroundStyle(p.acc)
                    .background(p.onAcc, in: RoundedRectangle(cornerRadius: 3))
            }
            .foregroundStyle(p.onAcc)
            .frame(maxWidth: .infinity, minHeight: 60)
            .doubleBorder(fill: p.acc, color: p.onAcc)
        }
        .buttonStyle(PressStyle())
        .sensoryFeedback(.selection, trigger: count)
    }
}

struct LinkIndicator: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p
    /// Phone header with the switch: the word LINK is left out while live (the filled square says it).
    var compact = false

    var body: some View {
        let summary = app.linkSummary
        // One computer: its name and state, as before. Several: the summary, `LINK 2/3`.
        let name = app.singleHost?.name
        let text: String = if let name {
            compact && summary.label == "LINK" ? name : "\(name) \(summary.label)"
        } else {
            summary.label
        }
        Button { app.showingLinks = true } label: {
            HStack(spacing: 6) {
                if summary.demo {
                    // The demo: DEMO alone, never LINK or a computer's name.
                    DemoBadge()
                } else {
                    LinkSquare(on: summary.anyLive)
                    Text(text)
                        .font(.dot(13, relativeTo: .caption))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(p.muted)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(summary.accessibilityText)
        .accessibilityHint("Lists each computer and its state")
        .popover(isPresented: Bindable(app).showingLinks) {
            LinkList()
                .presentationCompactAdaptation(.popover)
        }
    }
}

/// Today's offline box, for one computer: what's wrong, the Tailscale line, when it last answered.
private struct OfflineBanner: View {
    @Environment(\.palette) private var p
    let host: HostModel

    var body: some View {
        let error = host.lastError ?? .unreachable(nil)
        let e = error.explanation(host: host.config.host, name: host.name)
        VStack(alignment: .leading, spacing: 4) {
            Text(e.title).font(.dot(15))
            Text(e.detail).font(.dot(12)).foregroundStyle(p.muted)
            if error.isUnreachable {
                SetupLinks.tailscale.font(.dot(12)).padding(.vertical, 2)
            }
            if let updated = host.lastUpdated {
                Text("Last updated \(updated.formatted(date: .omitted, time: .shortened))")
                    .font(.dot(12))
                    .foregroundStyle(p.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .doubleBorder()
        .padding(.top, 6)
    }
}

extension AppModel {
    /// The empty state's text: which sessions show, that plain terminals don't, and how to start
    /// one. `canStartHere` adds "or start one here" (true), leaves it out (false), or, on the
    /// overviews, stops after the first two sentences (nil).
    func noSessionsDetail(canStartHere: Bool?) -> String {
        let place = hosts.count == 1 ? "on \(hosts[0].name)" : "on your computers"
        let shows = "Pocket shows the Claude Code sessions running in herdr \(place). Ordinary terminals don't appear."
        guard let canStartHere else { return shows }
        return shows + " To start one, open a pane in herdr and run \u{201C}claude\u{201D}"
            + (canStartHere ? ", or start one here." : ".")
    }
}
