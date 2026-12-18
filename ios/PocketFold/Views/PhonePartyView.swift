import SwiftUI

/// The phone header: POCKET, the MENU ◀▶ PARTY switch, the link and settings. Used by Home and
/// Party in compact width; the iPad's two columns have the full-width TopBar instead.
struct PhoneHeader: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p

    var body: some View {
        @Bindable var app = app
        HStack(alignment: .center, spacing: 8) {
            Text("POCKET").font(.dot(24)).tracking(2).lineLimit(1).fixedSize()
            Spacer(minLength: 4)
            // Tower and Timeline need the iPad's width: the phone's switch is always MENU/PARTY.
            SlideSwitch(on: $app.showOverview.animation(.snappy(duration: 0.3)), off: "MENU", onLabel: "PARTY", compact: true)
                .fixedSize()
            Spacer(minLength: 4)
            LinkIndicator(compact: true)
            Button { app.showingSettings = true } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 18, weight: .bold))
                    .frame(width: 40, height: 44)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Settings")
        }
        .foregroundStyle(p.fg)
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.bottom, 8)
        .sheet(isPresented: $app.showingSettings) { SettingsView().pairingSheet(.settings) }
    }
}

/// Party on the phone: a herder strip on top (tap for the full card), then one card per project,
/// the waiting one first and red. A tap pushes that project's session.
struct PhonePartyView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p
    @State private var showHerder = false

    var body: some View {
        VStack(spacing: 0) {
            PhoneHeader()
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let party = app.party(now: context.date)
                ScrollView {
                    VStack(spacing: 14) {
                        Button { showHerder = true } label: { HerderStrip() }
                            .buttonStyle(PressStyle())
                            .accessibilityHint("Shows the herder card")
                        if !app.hasLoaded {
                            Text("Connecting…").font(.dot(15)).foregroundStyle(p.muted).padding(.top, 40)
                        } else if party.isEmpty {
                            StateMessage(title: "No Claude sessions yet.", detail: app.noSessionsDetail(canStartHere: nil))
                        } else {
                            QuestCards(wide: false)
                            ForEach(party) { member in
                                PhonePartyCard(member: member, status: Overview.phoneStatus(
                                    member, pendings: app.pendings, waitingSince: app.waitingSince, now: context.date)) {
                                    app.openProject(member)
                                }
                                .opacity(app.isDimmed(member) ? 0.5 : 1)
                            }
                            .opacity(app.allOffline ? 0.5 : 1)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    .padding(.bottom, 12)
                }
                .refreshable { await app.refresh() }
            }
        }
        .foregroundStyle(p.fg)
        .safeAreaInset(edge: .bottom) {
            if let first = app.waiting.first {
                PhoneAnswerBar(count: app.waiting.count) { app.answerNextFromOverview() }
                    .id(first.id)
            }
        }
        .sheet(isPresented: $showHerder) {
            ScrollView {
                HerderCard(layout: .column).padding(.horizontal, 16).padding(.top, 28)
            }
            .background(p.bg)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }
}

/// The slim herder strip: sheep, host, three all-time numbers, and the medals in a row.
private struct HerderStrip: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p

    var body: some View {
        let herder = Herder(app.stats)
        let combined = app.combinedStats
        let earned = Medal.allCases.map { combined.earned($0) }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Sheep(mood: SheepMood(waiting: app.waiting.count,
                                      working: app.agents.filter { $0.status == .working }.count))
                    .scaleEffect(0.6, anchor: .leading)
                    .frame(width: 40, height: 32, alignment: .leading)
                VStack(alignment: .leading, spacing: 1) {
                    Text((app.singleHost?.name ?? "herder").uppercased()).font(.dot(15)).lineLimit(1)
                    Text("since \(StatFormat.day(herder.since, timeZone: app.stats?.timeZone))")
                        .font(.mono(10.5)).foregroundStyle(p.muted).lineLimit(1)
                    StatsWithoutLine(size: 10.5)
                }
                Spacer(minLength: 6)
                number(StatFormat.compact(herder.sessions), "SESS")
                number(StatFormat.compact(herder.toolCalls), "TOOLS")
                number(StatFormat.compact(herder.answers), "ANSW")
            }
            HStack(spacing: 6) {
                Text("MEDALS \(earned.filter { $0 }.count)/\(earned.count)")
                    .font(.dot(11)).foregroundStyle(p.muted).fixedSize()
                ForEach(Array(Medal.allCases.enumerated()), id: \.offset) { i, medal in
                    Text(earned[i] ? medal.glyph : "?")
                        .font(.dot(medal.glyph.count > 2 && earned[i] ? 8 : 11))
                        .foregroundStyle(earned[i] ? p.bg : p.muted)
                        .frame(width: 24, height: 24)
                        .background(earned[i] ? p.fg : .clear, in: Circle())
                        .overlay {
                            if !earned[i] { Circle().strokeBorder(p.rule, style: StrokeStyle(lineWidth: 1.5, dash: [2, 2])) }
                        }
                }
                Spacer(minLength: 0)
                Text("▶\u{FE0E}").font(.dot(11)).foregroundStyle(p.muted)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 14)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doubleBorder()
        .boxTag("HERDER")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Herder: \(herder.sessions.map(String.init) ?? "unknown") sessions, medals \(earned.filter { $0 }.count) of \(earned.count)")
    }

    private func number(_ value: String, _ label: String) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(value).font(.dot(15)).lineLimit(1)
            Text(label).font(.dot(9)).tracking(0.8).foregroundStyle(p.muted)
        }
        .fixedSize()
    }
}

private struct PhonePartyCard: View {
    @Environment(\.palette) private var p
    let member: PartyMember
    let status: String
    let action: () -> Void

    var body: some View {
        let waiting = member.state.needsYou
        let color = p.badgeColor(BadgeStyle(project: member.project, colorCount: p.badges.count))
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 6) {
                    ProjectBadge(project: member.project, mark: member.state.mark, size: 42, urgentMark: waiting)
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text("LV").font(.dot(10)).foregroundStyle(p.muted)
                        Text(member.level.map(String.init) ?? StatFormat.none).font(.dot(14))
                    }
                }
                .frame(width: 54)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(member.title).font(.dot(14.5)).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(status).font(.dot(11)).foregroundStyle(waiting ? p.acc : p.muted).lineLimit(1)
                    }
                    ThinBar(label: "ACT", value: member.activity, fill: color)
                    ThinBar(label: "SHARE", value: member.share, fill: p.fg)
                    moves
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .doubleBorder(color: waiting ? p.acc : nil)
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(waiting ? "Opens the prompt" : "Opens the latest session")
    }

    /// The top three moves on one line: `BASH 2,414 · READ 310 · WRITE 151`.
    private var moves: some View {
        let top = (member.moves ?? []).prefix(3)
        let line: Text = top.isEmpty
            ? Text(StatFormat.none)
            : top.enumerated().reduce(Text("")) { text, item in
                let (i, move) = item
                let count = Text(" \(move.count.formatted(.number.grouping(.automatic)))").foregroundStyle(p.fg)
                return text + Text(i == 0 ? "" : " · ") + Text(move.label) + count
            }
        return line
            .font(.mono(11))
            .foregroundStyle(p.muted)
            .lineLimit(1)
    }
}

/// ACT and SHARE, slimmer than the iPad's.
private struct ThinBar: View {
    @Environment(\.palette) private var p
    let label: String
    let value: Double?
    let fill: Color

    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(.dot(10)).foregroundStyle(p.muted).frame(width: 38, alignment: .leading)
            GeometryReader { geo in
                Rectangle().fill(fill)
                    .frame(width: max(0, (geo.size.width - 6) * (value ?? 0)))
                    .padding(3)
            }
            .frame(height: 13)
            .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(p.border, lineWidth: 2) }
            Text(StatFormat.percent(value)).font(.dot(11)).frame(width: 32, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label == "ACT" ? "Activity today" : "Share of today")
        .accessibilityValue(StatFormat.percent(value))
    }
}

/// ANSWER NEXT across the bottom, the round red A on the right.
private struct PhoneAnswerBar: View {
    @Environment(\.palette) private var p
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("ANSWER NEXT").font(.dot(13)).tracking(1)
                    Text("\(count) waiting").font(.dot(11))
                }
                .foregroundStyle(p.acc)
                Text("A")
                    .font(.dot(26))
                    .foregroundStyle(p.onAcc)
                    .frame(width: 58, height: 58)
                    .background(p.acc, in: Circle())
                    .overlay { Circle().strokeBorder(p.onAcc, lineWidth: 2).padding(4) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(p.bg)
            .overlay(alignment: .top) { Rectangle().fill(p.rule).frame(height: 2) }
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Answer next, \(count) waiting")
        .sensoryFeedback(.selection, trigger: count)
    }
}
