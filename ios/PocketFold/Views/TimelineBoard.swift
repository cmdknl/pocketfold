import SwiftUI

/// Air-traffic control for the day: four headline numbers, one lane per session, the week's busy
/// hours and today's tool mix.
struct TimelineBoard: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            TimelineView(.periodic(from: .now, by: 30)) { context in
                ScrollView {
                    VStack(spacing: 22) {
                        VStack(spacing: 8) {
                            headline(columns: landscape ? 4 : 2)
                            StatsWithoutLine(size: 12)
                        }
                        LanesBox(now: context.date, labelWidth: landscape ? 240 : 190)
                        if landscape {
                            HStack(alignment: .top, spacing: 18) {
                                HeatBox()
                                MixBox()
                            }
                        } else {
                            HeatBox()
                            MixBox()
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

    private func headline(columns: Int) -> some View {
        let t = TodayTotals(app.stats)
        let waiting = app.waiting
        let first = waiting.first
        let asked = first.flatMap { app.pendings[$0.id] }.flatMap(PendingSummary.headline) ?? "needs you"
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: columns), spacing: 16) {
            BigNumber(value: StatFormat.minutes(t.workedMinutes), label: "CLAUDE WORKED",
                      detail: t.sessionsWorked.map { "across \($0) sessions" } ?? StatFormat.none)
            BigNumber(value: StatFormat.minutes(t.waitedMinutes), label: "WAITED ON YOU",
                      detail: t.waits.map { $0 == 1 ? "in 1 prompt" : "in \($0) prompts" } ?? StatFormat.none)
            BigNumber(value: StatFormat.duration(ms: t.quickestAnswerMs), label: "QUICKEST ANSWER",
                      detail: t.answers.map { $0 == 1 ? "1 answer from Pocket" : "\($0) answers from Pocket" } ?? StatFormat.none)
            BigNumber(value: "\(waiting.count)", label: "NEEDS YOU NOW",
                      detail: first.map { "\($0.place) · \(asked)" } ?? "nothing waits",
                      urgent: !waiting.isEmpty)
        }
    }
}

private struct BigNumber: View {
    @Environment(\.palette) private var p
    let value: String
    let label: String
    let detail: String
    var urgent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.dot(30)).foregroundStyle(urgent ? p.acc : p.fg).lineLimit(1)
            Text(label).font(.dot(11)).tracking(1).foregroundStyle(p.muted)
            Text(detail).font(.mono(11)).foregroundStyle(urgent ? p.acc : p.muted).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .doubleBorder(color: urgent ? p.acc : nil)
        .accessibilityElement(children: .combine)
    }
}

/// One lane per session today, on a shared clock axis with a now line.
private struct LanesBox: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p
    let now: Date
    let labelWidth: CGFloat

    var body: some View {
        let axis = Timeline.axis(app.stats, now: now)
        let combined = app.combinedStats
        let lanes = app.labelsComputers
            ? Timeline.lanes(combined.each, agents: app.agents, axis: axis, now: now)
            : Timeline.lanes(app.stats, agents: app.agents, axis: axis, now: now)
        let startLabel = axis.hours.first.map { String(format: "%02d:00", $0) } ?? StatFormat.none
        VStack(alignment: .leading, spacing: 0) {
            if app.stats == nil {
                Text(app.statsCounting ? "Counting…" : "The timeline needs numbers from the backend.")
                    .font(.dot(14)).foregroundStyle(p.muted).padding(.vertical, 18)
            } else if lanes.isEmpty {
                Text("Nothing happened yet today.").font(.dot(14)).foregroundStyle(p.muted).padding(.vertical, 18)
            } else {
                hourAxis(axis)
                ForEach(lanes) { lane in
                    LaneRow(lane: lane, nowX: axis.x(now), labelWidth: labelWidth) {
                        if let id = lane.agentID { app.openFromOverview(id) }
                    }
                }
                legend
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 18)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doubleBorder()
        .boxTag("TODAY · \(startLabel) → NOW")
    }

    private func hourAxis(_ axis: Timeline.Axis) -> some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: labelWidth)
            GeometryReader { geo in
                let step = geo.size.width / CGFloat(max(1, axis.hours.count))
                ForEach(Array(axis.hours.enumerated()), id: \.offset) { i, hour in
                    Text(String(format: "%02d", hour))
                        .font(.dot(11))
                        .foregroundStyle(p.muted)
                        .offset(x: CGFloat(i) * step)
                }
            }
            .frame(height: 16)
        }
        .padding(.bottom, 4)
    }

    private var legend: some View {
        HStack(spacing: 20) {
            Color.clear.frame(width: labelWidth - 20)
            key("working") { Rectangle().fill(p.fg.opacity(0.7)) }
            key("waited on you") { HatchBar() }
            key("needs you now") { Rectangle().fill(p.acc) }
        }
        .padding(.top, 10)
    }

    private func key<S: View>(_ text: String, @ViewBuilder swatch: () -> S) -> some View {
        HStack(spacing: 6) {
            swatch().frame(width: 18, height: 8)
            Text(text).font(.dot(11)).foregroundStyle(p.muted)
        }
    }
}

private struct LaneRow: View {
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let lane: Timeline.Lane
    let nowX: Double
    let labelWidth: CGFloat
    let action: () -> Void

    var body: some View {
        let color = p.badgeColor(BadgeStyle(project: lane.project, colorCount: p.badges.count))
        Button(action: action) {
            HStack(spacing: 0) {
                HStack(spacing: 8) {
                    ProjectBadge(project: lane.project, size: 22)
                    Text(lane.title).font(.dot(13)).lineLimit(1).foregroundStyle(lane.agentID == nil ? p.muted : p.fg)
                }
                .frame(width: labelWidth, alignment: .leading)
                GeometryReader { geo in
                    let w = geo.size.width
                    ZStack(alignment: .leading) {
                        Rectangle().fill(p.rule).frame(height: 1)
                        ForEach(Array(lane.segments.enumerated()), id: \.offset) { _, s in
                            segment(s, color: color)
                                .frame(width: max(2, CGFloat(s.to - s.from) * w), height: 10)
                                .offset(x: CGFloat(s.from) * w)
                        }
                        Rectangle().fill(p.fg).frame(width: 1.5, height: 24).offset(x: CGFloat(nowX) * w)
                    }
                    .frame(height: geo.size.height)
                }
            }
            .frame(height: 30)
        }
        .buttonStyle(PressStyle())
        .disabled(lane.agentID == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lane.title)
        .accessibilityHint(lane.agentID == nil ? "" : "Opens the session")
    }

    @ViewBuilder
    private func segment(_ s: Timeline.Segment, color: Color) -> some View {
        switch s.kind {
        case .working: Rectangle().fill(color)
        case .waited: HatchBar()
        case .needsYouNow:
            TimelineView(.periodic(from: .now, by: 0.6)) { context in
                let on = reduceMotion || Int(context.date.timeIntervalSinceReferenceDate / 0.6) % 2 == 0
                Rectangle().fill(p.acc.opacity(on ? 1 : 0.35))
            }
        }
    }
}

/// A past wait: hatched, never red.
private struct HatchBar: View {
    @Environment(\.palette) private var p

    var body: some View {
        Canvas { context, size in
            var path = Path()
            var x: CGFloat = -size.height
            while x < size.width {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += 4
            }
            context.stroke(path, with: .color(p.muted), lineWidth: 1)
        }
        .overlay { Rectangle().strokeBorder(p.muted, lineWidth: 1) }
        .clipped()
    }
}

/// Which hours of the week are busy.
private struct HeatBox: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let rows = Timeline.heat(app.stats), !rows.isEmpty {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 2) {
                        Text(row.day).font(.dot(10)).foregroundStyle(p.muted).frame(width: 30, alignment: .leading)
                        ForEach(Array(row.levels.enumerated()), id: \.offset) { _, v in
                            Rectangle()
                                .fill(v > 0 ? p.fg.opacity(0.15 + 0.85 * v) : p.panel)
                                .overlay { if v == 0 { Rectangle().strokeBorder(p.rule, lineWidth: 1) } }
                                .frame(maxWidth: .infinity)
                                .frame(height: 13)
                        }
                    }
                }
                HStack(spacing: 0) {
                    Color.clear.frame(width: 32)
                    ForEach([0, 6, 12, 18], id: \.self) { h in
                        Text(String(format: "%02d", h)).font(.dot(10)).foregroundStyle(p.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, 2)
            } else {
                Text(StatFormat.none).font(.dot(20)).foregroundStyle(p.muted)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 18)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doubleBorder()
        .boxTag("BUSY HOURS · THIS WEEK")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Busy hours this week")
    }
}

/// What Claude spends its tool calls on today.
private struct MixBox: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p

    var body: some View {
        let mix = Timeline.toolMix(app.stats)
        let total = mix?.reduce(0) { $0 + $1.count }
        VStack(alignment: .leading, spacing: 12) {
            if let mix, !mix.isEmpty {
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        ForEach(Array(mix.enumerated()), id: \.offset) { i, part in
                            Rectangle().fill(color(i, part))
                                .frame(width: max(2, (geo.size.width - CGFloat(mix.count - 1) * 2) * part.share))
                        }
                    }
                }
                .frame(height: 18)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), alignment: .leading, spacing: 6) {
                    ForEach(Array(mix.enumerated()), id: \.offset) { i, part in
                        HStack(spacing: 6) {
                            Rectangle().fill(color(i, part)).frame(width: 10, height: 10)
                            Text("\(part.label) \(StatFormat.percent(part.share))").font(.dot(11)).lineLimit(1)
                        }
                    }
                }
            } else {
                Text(mix == nil ? StatFormat.none : "No tool calls yet today.").font(.dot(mix == nil ? 20 : 14)).foregroundStyle(p.muted)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 18)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doubleBorder()
        .boxTag("TOOL MIX · TODAY · \(StatFormat.count(total)) CALLS")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tool mix today: " + (mix ?? []).map { "\($0.label) \(StatFormat.percent($0.share))" }.joined(separator: ", "))
    }

    private func color(_ i: Int, _ part: Timeline.MixPart) -> Color {
        part.label == "OTHER" || p.badges.isEmpty ? p.border : p.badges[i % p.badges.count]
    }
}
