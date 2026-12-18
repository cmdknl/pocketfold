import Foundation

// Every computer's `/v0/stats` as one set of numbers for the overview's herder card, Records,
// Today and Timeline (docs/multi-host.md, "Decisions so far"). Pure; nothing is stored. Party
// members and Tower tiles don't use this: they keep their own computer's numbers.

/// Why a computer's numbers aren't in the total.
enum StatsGap: Equatable, Sendable {
    /// Can't be reached: anything it sent earlier is left out too, so a stale wait never keeps
    /// growing on the Timeline.
    case unreachable
    /// It answered 503 `stats_not_ready`: still reading transcripts after a start.
    case counting
    /// It answered 404: a backend from before stats.
    case olderBackend
    /// Not fetched yet.
    case loading

    var text: String {
        switch self {
        case .unreachable: "can't be reached"
        case .counting: "still counting"
        case .olderBackend: "older backend"
        case .loading: "loading"
        }
    }
}

/// One computer as the combiner sees it: its name and either its numbers or why there are none.
struct StatsSource: Equatable, Sendable {
    let name: String
    var stats: Stats?
    var gap: StatsGap?
}

struct CombinedStats: Equatable, Sendable {
    /// The total, shaped like one backend's answer so the boards read it as before. Nil when no
    /// computer has numbers.
    var stats: Stats?
    /// Each computer's own numbers, for medals (a medal counts when one computer earned it) and
    /// the Timeline's lanes (labelled with their computer).
    var each: [(name: String, stats: Stats)] = []
    /// The computer whose "most at once" is the peak, to name next to it.
    var peakOn: String?
    /// Computers left out, in order, with why.
    var without: [(name: String, gap: StatsGap)] = []

    static func == (a: CombinedStats, b: CombinedStats) -> Bool {
        a.stats == b.stats && a.each.map(\.stats) == b.each.map(\.stats) && a.each.map(\.name) == b.each.map(\.name)
            && a.peakOn == b.peakOn
            && a.without.map(\.name) == b.without.map(\.name) && a.without.map(\.gap) == b.without.map(\.gap)
    }

    func earned(_ medal: Medal) -> Bool { each.contains { medal.earned($0.stats) } }

    /// Every computer that has none is still counting: show "Counting…" rather than `—`.
    var counting: Bool { stats == nil && !without.isEmpty && without.allSatisfy { $0.gap == .counting } }

    /// The muted line under a partial total: `without macbook (can't be reached)`, or with several
    /// `without macbook (can't be reached), mybox (still counting)`. Nil when nothing is missing.
    var withoutLine: String? {
        guard !without.isEmpty else { return nil }
        return "without " + without.map { "\($0.name) (\($0.gap.text))" }.joined(separator: ", ")
    }
}

enum StatsCombine {
    static func combine(_ sources: [StatsSource]) -> CombinedStats {
        var result = CombinedStats()
        let present = sources.compactMap { s in s.stats.map { (s.name, $0) } }
        result.each = present.map { (name: $0.0, stats: $0.1) }
        result.without = sources.filter { $0.stats == nil }.map { ($0.name, $0.gap ?? .loading) }
        guard let first = present.first?.1 else { return result }
        let all = present.map(\.1)

        // Most at once: the highest single computer's, never a sum.
        let peak = present.compactMap { name, s in s.records.mostWorkingAtOnce.map { (name, $0) } }
            .reduce(nil as (String, Concurrency)?) { best, next in
                guard let best else { return next }
                return next.1.count > best.1.count ? next : best
            }
        result.peakOn = peak?.0

        result.stats = Stats(
            generatedAt: all.map(\.generatedAt).max() ?? first.generatedAt,
            // Each computer's own day, added up. The clock is the first one's; the date the latest.
            timeZone: first.timeZone,
            today: all.map(\.today).max() ?? first.today,
            dataSince: all.compactMap(\.dataSince).min(),
            observedSince: all.map(\.observedSince).min() ?? first.observedSince,
            // Per project per computer: the same project on two computers stays two entries.
            projects: all.flatMap(\.projects),
            sessions: all.flatMap(\.sessions),
            week: addWeeks(all.map(\.week)),
            phone: PhoneStats(
                today: add(all.map(\.phone.today)),
                allTime: add(all.map(\.phone.allTime)),
                firstAnswerAt: all.compactMap(\.phone.firstAnswerAt).min(),
                firstImageAt: all.compactMap(\.phone.firstImageAt).min()),
            records: StatRecords(
                busiestDay: highest(all.compactMap(\.records.busiestDay), by: \.toolCalls),
                longestTurn: highest(all.compactMap(\.records.longestTurn), by: \.minutes),
                mostOfOneTool: highest(all.compactMap(\.records.mostOfOneTool), by: \.count),
                mostWorkingAtOnce: peak?.1))
        return result
    }

    /// Counts add up; the quickest answer is the lowest.
    static func add(_ counts: [PhoneCounts]) -> PhoneCounts {
        PhoneCounts(
            prompts: counts.reduce(0) { $0 + $1.prompts },
            answers: counts.reduce(0) { $0 + $1.answers },
            images: counts.reduce(0) { $0 + $1.images },
            started: counts.reduce(0) { $0 + $1.started },
            closed: counts.reduce(0) { $0 + $1.closed },
            quickestAnswerMs: counts.compactMap(\.quickestAnswerMs).min())
    }

    /// The week's hours added up by date and hour, each computer by its own dates: the last
    /// seven dates any computer has, oldest first.
    static func addWeeks(_ weeks: [WeekStats]) -> WeekStats {
        var byDay: [String: [Int]] = [:]
        for week in weeks {
            for (i, day) in week.days.enumerated() where i < week.hourly.count {
                let row = week.hourly[i]
                var sum = byDay[day] ?? Array(repeating: 0, count: 24)
                for h in 0..<min(24, row.count) { sum[h] += row[h] }
                byDay[day] = sum
            }
        }
        let days = Array(byDay.keys.sorted().suffix(7))
        return WeekStats(days: days, hourly: days.map { byDay[$0]! })
    }

    /// The highest; on a tie the first computer's.
    static func highest<T>(_ items: [T], by value: (T) -> Int) -> T? {
        items.reduce(nil as T?) { best, next in
            guard let best else { return next }
            return value(next) > value(best) ? next : best
        }
    }
}
