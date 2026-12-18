import SwiftUI

/// The default overview: each project is a party member, with a herder card beside them.
/// Landscape puts the herder card on the right; portrait puts it below as a strip.
struct PartyView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let party = app.party(now: context.date)
                ScrollView {
                    // Quests and NEW QUEST span the full width above both columns, so the herder
                    // card's top lines up with the first row of project cards.
                    VStack(spacing: 22) {
                        if app.hasLoaded && !party.isEmpty {
                            QuestCards(wide: true)
                                .opacity(app.allOffline ? 0.5 : 1)
                        }
                        if landscape {
                            HStack(alignment: .top, spacing: 20) {
                                members(party).frame(maxWidth: .infinity, alignment: .top)
                                HerderCard(layout: .column).frame(width: 340)
                            }
                        } else {
                            VStack(spacing: 26) {
                                members(party)
                                HerderCard(layout: .strip)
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
    private func members(_ party: [PartyMember]) -> some View {
        if !app.hasLoaded {
            Text("Connecting…").font(.dot(15)).foregroundStyle(p.muted)
                .frame(maxWidth: .infinity, minHeight: 200)
        } else if party.isEmpty {
            StateMessage(title: "No Claude sessions yet.", detail: app.noSessionsDetail(canStartHere: nil))
        } else {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 22) {
                ForEach(party) { member in
                    PartyCard(member: member) { app.openProject(member) }
                        .opacity(app.isDimmed(member) ? 0.5 : 1)
                }
            }
            .opacity(app.allOffline ? 0.5 : 1)
        }
    }
}

private struct PartyCard: View {
    @Environment(\.palette) private var p
    let member: PartyMember
    let action: () -> Void

    var body: some View {
        let waiting = member.state.needsYou
        let color = p.badgeColor(BadgeStyle(project: member.project, colorCount: p.badges.count))
        Button(action: action) {
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 8) {
                    ProjectBadge(project: member.project, size: 64)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("LV").font(.dot(12)).foregroundStyle(p.muted)
                        Text(member.level.map(String.init) ?? StatFormat.none).font(.dot(16))
                    }
                    Text(member.state.text)
                        .font(.dot(11))
                        .foregroundStyle(waiting ? p.acc : p.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(width: 76)
                VStack(alignment: .leading, spacing: 8) {
                    Text(member.title).font(.dot(15)).lineLimit(1)
                    StatBar(label: "ACT", value: member.activity, fill: color)
                    StatBar(label: "SHARE", value: member.share, fill: p.fg)
                    moves
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 176, alignment: .topLeading)
            .doubleBorder(color: waiting ? p.acc : nil)
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(waiting ? "Opens the prompt" : "Opens the latest session")
    }

    private var moves: some View {
        let list = member.moves ?? []
        let cells: [(String, String)] = (0..<4).map { i in
            i < list.count ? (list[i].label, list[i].count.formatted(.number.grouping(.automatic))) : (StatFormat.none, "")
        }
        return Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
            ForEach(0..<2, id: \.self) { row in
                GridRow {
                    ForEach(0..<2, id: \.self) { col in
                        let cell = cells[row * 2 + col]
                        HStack {
                            Text(cell.0).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(cell.1).foregroundStyle(p.muted).lineLimit(1).fixedSize()
                        }
                        .font(.dot(12))
                    }
                }
            }
        }
        .padding(.top, 6)
        .overlay(alignment: .top) {
            Rectangle().stroke(p.rule, style: StrokeStyle(lineWidth: 1, dash: [3, 3])).frame(height: 1)
        }
        .accessibilityLabel(list.isEmpty ? "Moves unknown" : "Moves: " + list.map { "\($0.label) \($0.count)" }.joined(separator: ", "))
    }
}

/// An RPG-style meter: label, a bordered bar, the value. Empty with `—` when unknown.
private struct StatBar: View {
    @Environment(\.palette) private var p
    let label: String
    let value: Double?
    let fill: Color

    var body: some View {
        HStack(spacing: 8) {
            Text(label).frame(width: 40, alignment: .leading).foregroundStyle(p.muted)
            GeometryReader { geo in
                Rectangle().fill(fill)
                    .frame(width: max(0, (geo.size.width - 6) * (value ?? 0)))
                    .padding(3)
            }
            .frame(height: 16)
            .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(p.border, lineWidth: 2) }
            Text(StatFormat.percent(value)).frame(width: 38, alignment: .trailing)
        }
        .font(.dot(11))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label == "ACT" ? "Activity today" : "Share of today")
        .accessibilityValue(StatFormat.percent(value))
    }
}

/// All-time numbers and medals.
struct HerderCard: View {
    enum Layout { case column, strip }

    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p
    let layout: Layout

    var body: some View {
        let herder = Herder(app.stats)
        Group {
            switch layout {
            case .column:
                VStack(alignment: .leading, spacing: 0) {
                    top(herder)
                    rows(herder)
                    medals.padding(.top, 14)
                }
            case .strip:
                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 0) {
                        top(herder)
                        rows(herder)
                    }
                    medals.frame(maxWidth: 360)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 14)
        .doubleBorder()
        .boxTag("HERDER")
    }

    private func top(_ herder: Herder) -> some View {
        let waiting = app.waiting.count
        let working = app.agents.filter { $0.status == .working }.count
        return HStack(spacing: 14) {
            Sheep(mood: SheepMood(waiting: waiting, working: working))
            VStack(alignment: .leading, spacing: 2) {
                Text((app.singleHost?.name ?? "herder").uppercased()).font(.dot(20))
                Text("herding since \(StatFormat.day(herder.since, timeZone: app.stats?.timeZone))")
                    .font(.mono(11)).foregroundStyle(p.muted)
                StatsWithoutLine()
            }
        }
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(p.rule).frame(height: 2) }
        .padding(.bottom, 4)
    }

    private func rows(_ herder: Herder) -> some View {
        VStack(spacing: 0) {
            row("sessions", StatFormat.count(herder.sessions))
            row("tool calls", StatFormat.count(herder.toolCalls))
            row("answers from Pocket", StatFormat.count(herder.answers))
            row("photos sent", StatFormat.count(herder.photos))
            row("quickest answer", StatFormat.duration(ms: herder.quickestAnswerMs))
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        StatRow(label: label, value: value)
    }

    private var medals: some View {
        let combined = app.combinedStats
        let earned = Medal.allCases.filter { combined.earned($0) }.count
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("MEDALS \(earned)/\(Medal.allCases.count)").font(.dot(12)).tracking(0.8).foregroundStyle(p.muted)
                Spacer()
                if app.statsCounting {
                    Text("counting…").font(.dot(12)).foregroundStyle(p.muted)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 12) {
                ForEach(Medal.allCases, id: \.self) { medal in
                    MedalView(medal: medal, earned: combined.earned(medal))
                }
            }
        }
    }
}

private struct MedalView: View {
    @Environment(\.palette) private var p
    let medal: Medal
    let earned: Bool

    var body: some View {
        VStack(spacing: 5) {
            Text(earned ? medal.glyph : "?")
                .font(.dot(medal.glyph.count > 2 && earned ? 12 : 16))
                .foregroundStyle(earned ? p.bg : p.muted)
                .frame(width: 40, height: 40)
                .background(earned ? p.fg : .clear, in: Circle())
                .overlay {
                    if earned {
                        Circle().strokeBorder(p.bg, lineWidth: 1.5).padding(3)
                    } else {
                        Circle().strokeBorder(p.rule, style: StrokeStyle(lineWidth: 2, dash: [3, 3]))
                    }
                }
            Text(medal.name)
                .font(.dot(10))
                .tracking(0.4)
                .foregroundStyle(earned ? p.fg : p.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .help(medal.rule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(medal.name.capitalized), \(earned ? "earned" : "locked")")
        .accessibilityHint(medal.rule)
    }
}

/// A label and a number on a dashed line, for the overview's boxes.
struct StatRow: View {
    @Environment(\.palette) private var p
    let label: String
    let value: String
    var detail: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(.dot(13))
            Spacer(minLength: 4)
            if let detail {
                Text(detail).font(.mono(11)).foregroundStyle(p.muted).lineLimit(1)
            }
            Text(value).font(.dot(20)).lineLimit(1)
        }
        .padding(.vertical, 5)
        .overlay(alignment: .bottom) {
            Rectangle().stroke(p.rule, style: StrokeStyle(lineWidth: 1, dash: [3, 3])).frame(height: 1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Every overview: ANSWER NEXT in the corner while something waits.
struct OverviewAnswerNext: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom) {
            if let first = app.waiting.first {
                HStack {
                    Spacer()
                    CornerAnswerButton(count: app.waiting.count) { app.answerNextFromOverview() }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 12)
                .id(first.id)
            }
        }
    }
}

/// ANSWER NEXT in the overview's corner: the round red A, only while something waits.
private struct CornerAnswerButton: View {
    @Environment(\.palette) private var p
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("ANSWER NEXT").font(.dot(13)).tracking(1)
                    Text("\(count) waiting").font(.dot(12))
                }
                .foregroundStyle(p.acc)
                Text("A")
                    .font(.dot(28))
                    .foregroundStyle(p.onAcc)
                    .frame(width: 66, height: 66)
                    .background(p.acc, in: Circle())
                    .overlay { Circle().strokeBorder(p.onAcc, lineWidth: 2).padding(4) }
            }
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Answer next, \(count) waiting")
        .sensoryFeedback(.selection, trigger: count)
    }
}
