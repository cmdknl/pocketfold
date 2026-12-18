import SwiftUI

/// The calm overview: the home status panel grown up. One tile per project with a pen of sheep
/// (one per session), today's hourly strip, and RECORDS and TODAY boxes.
struct TowerView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let party = app.party(now: context.date)
                ScrollView {
                    Group {
                        if landscape {
                            HStack(alignment: .top, spacing: 18) {
                                VStack(spacing: 22) {
                                    StatusPanel(sections: app.sections)
                                    tiles(party, columns: 3)
                                }
                                .frame(maxWidth: .infinity)
                                VStack(spacing: 22) {
                                    RecordsBox()
                                    TodayBox()
                                }
                                .frame(width: 330)
                            }
                        } else {
                            VStack(spacing: 22) {
                                StatusPanel(sections: app.sections)
                                tiles(party, columns: 2)
                                HStack(alignment: .top, spacing: 18) {
                                    RecordsBox()
                                    TodayBox()
                                }
                            }
                        }
                    }
                    .padding(20)
                    .frame(width: geo.size.width)
                }
                .refreshable { await app.refresh() }
            }
        }
        .foregroundStyle(p.fg)
        .modifier(OverviewAnswerNext())
    }

    @ViewBuilder
    private func tiles(_ party: [PartyMember], columns: Int) -> some View {
        if !app.hasLoaded {
            Text("Connecting…").font(.dot(15)).foregroundStyle(p.muted).frame(maxWidth: .infinity, minHeight: 200)
        } else if party.isEmpty {
            StateMessage(title: "No Claude sessions yet.", detail: app.noSessionsDetail(canStartHere: nil))
        } else {
            let peak = app.hosts.map { Tower.peak($0.stats) }.max() ?? 0
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 18), count: columns), spacing: 18) {
                ForEach(party) { member in
                    let hourly = app.stats(forHost: member.host)?.projects.first { $0.project == member.project }
                    TowerTile(member: member, today: hourly?.today, peak: peak) { app.openProject(member) }
                        .opacity(app.isDimmed(member) ? 0.5 : 1)
                        .frame(minWidth: 0, maxWidth: .infinity)
                }
            }
            .opacity(app.allOffline ? 0.5 : 1)
        }
    }
}

private struct TowerTile: View {
    @Environment(\.palette) private var p
    let member: PartyMember
    let today: ProjectDay?
    let peak: Int
    let action: () -> Void

    var body: some View {
        let waiting = member.state.needsYou
        let color = p.badgeColor(BadgeStyle(project: member.project, colorCount: p.badges.count))
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    ProjectBadge(project: member.project, size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(member.title).font(.dot(15)).lineLimit(1)
                        Text("\(member.state.text) · LV \(member.level.map(String.init) ?? StatFormat.none)")
                            .font(.mono(11))
                            .foregroundStyle(waiting ? p.acc : p.muted)
                            .lineLimit(1)
                    }
                }
                pen
                strip(color)
                HStack {
                    Text("\(StatFormat.count(today?.totalToolCalls)) calls")
                    Spacer()
                    Text("\(StatFormat.minutes(today?.workedMinutes)) worked")
                }
                .font(.dot(11))
                .foregroundStyle(p.muted)
            }
            .padding(12)
            // Equal columns: nothing inside may widen a tile.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
            .doubleBorder(color: waiting ? p.acc : nil)
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(waiting ? "Opens the prompt" : "Opens the latest session")
    }

    /// The sessions as sheep, most urgent first, in a fixed grid of up to two rows. More than
    /// fit: the last cell counts the rest as +N. The grid never makes the tile wider, and the pen
    /// keeps the height of two rows so tiles line up, with the flock centred in it.
    private var pen: some View {
        let order: [AgentStatus: Int] = [.blocked: 0, .working: 1]
        let herd = member.agents.sorted { (order[$0.status] ?? 2) < (order[$1.status] ?? 2) }
        let flock = Tower.flock(herd.count)
        let cells = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 4), count: Tower.penColumns)
        return VStack(spacing: 2) {
            Text(herd.count == 1 ? "1 session" : "\(herd.count) sessions")
                .font(.dot(11))
                .foregroundStyle(p.muted)
                .frame(maxWidth: .infinity, alignment: .trailing)
            LazyVGrid(columns: cells, spacing: 4) {
                ForEach(herd.prefix(flock.sheep)) { agent in
                    Sheep(mood: Tower.mood(agent))
                        .scaleEffect(0.6, anchor: .topLeading)
                        .frame(width: 38, height: 30, alignment: .topLeading)
                        .frame(maxWidth: .infinity)
                }
                if flock.more > 0 {
                    Text("+\(flock.more)")
                        .font(.dot(13))
                        .foregroundStyle(p.muted)
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
            }
            .frame(height: Tower.penRowHeight * CGFloat(Tower.penRows) + 4, alignment: .center)
        }
        .padding(.horizontal, 8)
        .padding(.top, 4)
        .padding(.bottom, 6)
        .frame(minWidth: 0, maxWidth: .infinity)
        .overlay {
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(p.rule, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(member.state.text), \(herd.count == 1 ? "1 session" : "\(herd.count) sessions")")
    }

    private func strip(_ color: Color) -> some View {
        let levels = Tower.strip(today?.hourly, peak: peak) ?? Array(repeating: 0, count: 24)
        return HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                Rectangle()
                    .fill(level > 0 ? color : p.rule)
                    .frame(height: level > 0 ? max(3, 18 * level) : 2)
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 18, alignment: .bottom)
        .accessibilityHidden(true)
    }
}

/// All-time highs, in place of the mock's RADIO log.
private struct RecordsBox: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Records.lines(app.stats, peakOn: app.labelsComputers ? app.combinedStats.peakOn : nil), id: \.label) { line in
                StatRow(label: line.label, value: line.value, detail: line.date)
            }
            StatsWithoutLine().padding(.top, 6)
        }
        .padding(.horizontal, 14)
        .padding(.top, 16)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        .doubleBorder()
        .boxTag("RECORDS")
    }
}

/// Today's counts across all projects.
private struct TodayBox: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p

    var body: some View {
        let t = TodayTotals(app.stats)
        VStack(spacing: 0) {
            StatRow(label: "tool calls", value: StatFormat.count(t.toolCalls))
            StatRow(label: "Claude worked", value: StatFormat.minutes(t.workedMinutes))
            StatRow(label: "waited on you", value: StatFormat.minutes(t.waitedMinutes))
            StatRow(label: "prompts", value: StatFormat.count(t.prompts))
            StatRow(label: "answers from Pocket", value: StatFormat.count(t.answers))
            if app.statsCounting {
                Text("counting…").font(.dot(12)).foregroundStyle(p.muted).padding(.top, 6)
            }
            StatsWithoutLine().padding(.top, 6)
        }
        .padding(.horizontal, 14)
        .padding(.top, 16)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        .doubleBorder()
        .boxTag("TODAY")
    }
}

#if DEBUG
/// Tiles with 1, 6 and 12 sessions at the narrowest column (iPad mini, landscape): none may widen.
#Preview("Tower tiles: 1, 6, 12 sessions") {
    let agent = { (i: Int, status: AgentStatus) in
        Agent(id: "s\(i)", title: "s\(i)", project: "p", status: status, lastActivity: .now, hasTranscript: true)
    }
    let members = [1, 6, 12].map { n in
        let agents = (0..<n).map { agent($0, $0 == 0 && n == 6 ? .blocked : $0 % 3 == 0 ? .working : .idle) }
        return PartyMember(project: "project-\(n)", agents: agents, state: Overview.state(agents, now: .now),
                           level: n, activity: 0.4, share: 0.2, moves: nil)
    }
    return HStack(alignment: .top, spacing: 18) {
        ForEach(members) { m in
            TowerTile(member: m, today: nil, peak: 0) {}.frame(minWidth: 0, maxWidth: .infinity)
        }
    }
    .frame(width: 3 * 230 + 2 * 18)
    .padding(20)
    .background(ThemeChoice.greyBrick.palette(.dark).bg)
    .environment(\.palette, ThemeChoice.greyBrick.palette(.dark))
}
#endif
