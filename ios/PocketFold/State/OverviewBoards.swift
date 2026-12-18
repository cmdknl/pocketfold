import Foundation

// Pure logic for Tower and Timeline (docs/design.md section 14). Like Party: live state from
// `/v0/agents`, numbers from `/v0/stats`, nil (shown as `—`) without stats.

/// The overviews the header switch can show.
enum OverviewKind: String, CaseIterable, Sendable {
    case party, tower, timeline

    var label: String { rawValue.uppercased() }

    /// The chosen overviews, stored as `party,tower`: known names only, in the fixed order, at
    /// least one (Party when nothing valid is stored).
    static func list(_ raw: String?) -> [OverviewKind] {
        let names = Set((raw ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        let kinds = allCases.filter { names.contains($0.rawValue) }
        return kinds.isEmpty ? [.party] : kinds
    }

    /// Ticking or unticking one in Settings: kept in the fixed order, and the last one can't go.
    static func toggled(_ kinds: [OverviewKind], _ kind: OverviewKind, on: Bool) -> [OverviewKind] {
        let set = on ? Set(kinds).union([kind]) : Set(kinds).subtracting([kind])
        let result = allCases.filter { set.contains($0) }
        return result.isEmpty ? kinds : result
    }

    /// What Settings says under its name.
    var detail: String {
        switch self {
        case .party: "party cards and medals"
        case .tower: "pens, records, today"
        case .timeline: "lanes, busy hours, tool mix"
        }
    }
}

enum Tower {
    /// One sheep per session: red with a ! when it waits, walking while it works, else asleep.
    static func mood(_ agent: Agent) -> SheepMood {
        switch agent.status {
        case .blocked: .alert
        case .working: .walking
        default: .sleeping
        }
    }

    /// Today's 24 hourly values as 0...1 against `peak`, the busiest hour of any project, so
    /// strips compare across tiles. Nil without stats for the project.
    static func strip(_ hourly: [Int]?, peak: Int) -> [Double]? {
        guard let hourly else { return nil }
        let padded = (hourly + Array(repeating: 0, count: 24)).prefix(24)
        return padded.map { peak > 0 ? Double($0) / Double(peak) : 0 }
    }

    /// A pen holds this many sheep per row, in at most this many rows.
    static let penColumns = 4
    static let penRows = 2
    static let penRowHeight: CGFloat = 30

    /// How many sessions show as sheep and how many are counted as +N. Up to a full pen all show;
    /// above that the last cell becomes +N. Together they are always `count`.
    static func flock(_ count: Int, columns: Int = penColumns, rows: Int = penRows) -> (sheep: Int, more: Int) {
        let room = max(1, columns * rows)
        return count <= room ? (count, 0) : (room - 1, count - (room - 1))
    }

    static func peak(_ stats: Stats?) -> Int {
        stats?.projects.flatMap(\.today.hourly).max() ?? 0
    }
}

/// The day's counts, for Tower's TODAY box and Timeline's headline numbers.
struct TodayTotals: Equatable, Sendable {
    var toolCalls: Int?
    var workedMinutes: Int?
    var waitedMinutes: Int?
    var prompts: Int?
    var answers: Int?
    var quickestAnswerMs: Int?
    /// Sessions with working time today, and waits today (one per waiting interval).
    var sessionsWorked: Int?
    var waits: Int?

    init(_ stats: Stats?) {
        guard let stats else { return }
        let days = stats.projects.map(\.today)
        toolCalls = days.reduce(0) { $0 + $1.totalToolCalls }
        workedMinutes = days.reduce(0) { $0 + $1.workedMinutes }
        waitedMinutes = days.reduce(0) { $0 + $1.waitedMinutes }
        prompts = days.reduce(0) { $0 + $1.prompts }
        answers = stats.phone.today.answers
        quickestAnswerMs = stats.phone.today.quickestAnswerMs
        sessionsWorked = stats.sessions.filter { $0.intervals.contains { $0.kind == .working } }.count
        waits = stats.sessions.reduce(0) { $0 + $1.intervals.filter { $0.kind == .waiting }.count }
    }
}

/// Tower's RECORDS box.
struct RecordLine: Equatable, Sendable {
    let label: String
    let value: String
    /// Nil for an empty record: the row then shows one `—`, not a dash for the date as well.
    let date: String?
}

enum Records {
    /// `peakOn`: the computer whose "most at once" this is, with two or more (`7 · on linuxbox`):
    /// the highest single computer's peak, never a sum.
    static func lines(_ stats: Stats?, peakOn: String? = nil) -> [RecordLine] {
        let r = stats?.records
        let none = StatFormat.none
        return [
            RecordLine(label: "busiest day", value: StatFormat.count(r?.busiestDay?.toolCalls), date: r?.busiestDay?.date),
            RecordLine(label: "most of one tool",
                       value: r?.mostOfOneTool.map { "\(ToolRow.label($0.tool)) \($0.count.formatted(.number.grouping(.automatic)))" } ?? none,
                       date: r?.mostOfOneTool?.date),
            RecordLine(label: "longest turn", value: StatFormat.minutes(r?.longestTurn?.minutes), date: r?.longestTurn?.date),
            RecordLine(label: "most at once",
                       value: r?.mostWorkingAtOnce.map { peak in
                           let n = StatFormat.count(peak.count)
                           return peakOn.map { "\(n) · on \($0)" } ?? n
                       } ?? StatFormat.none,
                       date: r?.mostWorkingAtOnce.map { StatFormat.day($0.at, timeZone: stats?.timeZone) }),
        ]
    }
}

enum Timeline {
    /// Today's time axis in the PC's zone: from the hour of the first activity to the end of the
    /// current hour, and at least three hours wide so short days still read. Never before midnight.
    struct Axis: Equatable, Sendable {
        let start: Date
        let end: Date
        /// Local clock hours to label, `start` up to the hour before `end`.
        let hours: [Int]

        /// 0...1 across the axis, clamped.
        func x(_ date: Date) -> Double {
            let span = end.timeIntervalSince(start)
            guard span > 0 else { return 0 }
            return min(1, max(0, date.timeIntervalSince(start) / span))
        }
    }

    static func calendar(_ stats: Stats?) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = stats.flatMap { TimeZone(identifier: $0.timeZone) } ?? .current
        return c
    }

    static func axis(_ stats: Stats?, now: Date) -> Axis {
        let cal = calendar(stats)
        let midnight = cal.startOfDay(for: now)
        let hourStart: (Date) -> Date = { cal.dateInterval(of: .hour, for: $0)?.start ?? $0 }
        let first = stats?.sessions.flatMap(\.intervals).map(\.start).filter { $0 >= midnight }.min()
        let end = hourStart(now).addingTimeInterval(3600)
        let latestStart = end.addingTimeInterval(-3 * 3600)
        let start = max(midnight, min(first.map(hourStart) ?? latestStart, latestStart))
        var hours: [Int] = []
        var t = start
        while t < end {
            hours.append(cal.component(.hour, from: t))
            t = t.addingTimeInterval(3600)
        }
        return Axis(start: start, end: end, hours: hours)
    }

    struct Segment: Equatable, Sendable {
        enum Kind: Sendable { case working, waited, needsYouNow }
        let kind: Kind
        let from: Double
        let to: Double
    }

    struct Lane: Identifiable, Equatable, Sendable {
        let id: String
        let project: String
        let title: String
        /// Set while the session is open in herdr, so a tap can open it.
        let agentID: String?
        let segments: [Segment]
    }

    /// One lane per session today. Working bars; waits hatched; red only for a wait still open on
    /// a session that is waiting right now. Oldest first.
    /// `computer`: with two or more, each computer's lanes are made apart and carry its name.
    static func lanes(_ stats: Stats?, agents: [Agent], axis: Axis, now: Date, computer: String? = nil) -> [Lane] {
        datedLanes(stats, agents: agents, axis: axis, now: now, computer: computer).sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// Every computer's lanes on one axis, oldest first, each labelled with its computer.
    static func lanes(_ each: [(name: String, stats: Stats)], agents: [Agent], axis: Axis, now: Date) -> [Lane] {
        each.flatMap { datedLanes($0.stats, agents: agents, axis: axis, now: now, computer: $0.name) }
            .sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// Lanes with their first start, for sorting.
    private static func datedLanes(_ stats: Stats?, agents: [Agent], axis: Axis, now: Date, computer: String?) -> [(Date, Lane)] {
        guard let stats else { return [] }
        let open = Dictionary(agents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let lanes: [(Date, Lane)] = stats.sessions.enumerated().compactMap { index, session in
            let agent = session.agent.flatMap { open[$0] }
            let segments: [Segment] = session.intervals.compactMap { interval in
                let end = interval.end ?? now
                let from = axis.x(interval.start), to = axis.x(end)
                guard to > from || interval.end == nil else { return nil }
                switch interval.kind {
                case .working: return Segment(kind: .working, from: from, to: to)
                case .waiting:
                    let now = interval.end == nil && agent?.status == .blocked
                    return Segment(kind: now ? .needsYouNow : .waited, from: from, to: to)
                case .unknown: return nil
                }
            }
            guard !segments.isEmpty || agent != nil else { return nil }
            // The computer before "closed", so the name survives a cut-off label.
            let on = computer.map { " · \($0)" } ?? ""
            let title = agent.map { $0.title + on } ?? "\(session.worktree ?? session.project)\(on) · closed"
            let plainID = session.sessionId ?? session.agent ?? "\(session.project)-\(index)"
            let id = computer.map { "\($0)/\(plainID)" } ?? plainID
            let first = session.intervals.map(\.start).min() ?? now
            return (first, Lane(id: id, project: session.project, title: title, agentID: agent?.id, segments: segments))
        }
        return lanes
    }

    struct MixPart: Equatable, Sendable {
        let label: String
        let count: Int
        let share: Double
    }

    /// Today's tool calls across projects, by chat label: the top five and OTHER.
    static func toolMix(_ stats: Stats?) -> [MixPart]? {
        guard let stats else { return nil }
        var tools: [String: Int] = [:]
        for project in stats.projects {
            for (tool, n) in project.today.toolCalls { tools[tool, default: 0] += n }
        }
        let ranked = Overview.moves(tools, limit: .max)
        let total = ranked.reduce(0) { $0 + $1.count }
        guard total > 0 else { return [] }
        var parts = ranked.prefix(5).map { MixPart(label: $0.label, count: $0.count, share: Double($0.count) / Double(total)) }
        let rest = ranked.dropFirst(5).reduce(0) { $0 + $1.count }
        if rest > 0 { parts.append(MixPart(label: "OTHER", count: rest, share: Double(rest) / Double(total))) }
        return parts
    }

    /// The week's hours as 0...1 against the busiest hour, one row per day, with weekday labels.
    static func heat(_ stats: Stats?) -> [(day: String, levels: [Double])]? {
        guard let stats else { return nil }
        let peak = stats.week.hourly.flatMap { $0 }.max() ?? 0
        let parse = Date.ISO8601FormatStyle().year().month().day()
        let cal = calendar(stats)
        return stats.week.hourly.enumerated().map { i, row in
            let day = i < stats.week.days.count ? stats.week.days[i] : ""
            let date = try? parse.parse(day)
            // `days` are local dates; noon UTC of that date has the same weekday everywhere.
            let label = date.map { d -> String in
                let weekday = cal.component(.weekday, from: d.addingTimeInterval(12 * 3600))
                return ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"][weekday - 1]
            } ?? ""
            let padded = (row + Array(repeating: 0, count: 24)).prefix(24)
            return (label, padded.map { peak > 0 ? Double($0) / Double(peak) : 0 })
        }
    }
}

extension StatFormat {
    /// `38m`, `5h 12m`.
    static func minutes(_ m: Int?) -> String {
        guard let m else { return none }
        return m < 60 ? "\(m)m" : String(format: "%dh %02dm", m / 60, m % 60)
    }
}
