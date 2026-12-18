import Foundation
import Testing
@testable import PocketFold

/// Adding up every computer's stats (State/StatsCombine.swift), by the rules in
/// docs/multi-host.md "Decisions so far".
@Suite struct StatsCombineTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// One computer's stats: `calls` tool calls today in pocketfold, plus whatever is passed.
    static func fx(
        host: String, project: String = "pocketfold", sessions: Int = 10, allCalls: Int = 100,
        today calls: Int = 5, worked: Int = 30, answers: Int = 2, images: Int = 1, closed: Int = 0,
        quickest: Int? = nil, busiest: Int = 50, turn: Int = 20, oneTool: Int = 30, atOnce: Int? = 3,
        hour: Int = 9, since: TimeInterval = 0, zone: String = "Europe/Amsterdam"
    ) -> Stats {
        var hourly = Array(repeating: 0, count: 24)
        hourly[hour] = calls
        var week = Array(repeating: Array(repeating: 0, count: 24), count: 7)
        week[6][hour] = calls
        return Stats(
            generatedAt: t0, timeZone: zone, today: "2027-01-15",
            dataSince: t0.addingTimeInterval(-86_400 * 10 + since), observedSince: t0.addingTimeInterval(-3600 + since),
            projects: [ProjectStats(
                project: project,
                today: ProjectDay(toolCalls: ["Bash": calls], hourly: hourly, workedMinutes: worked, waitedMinutes: 4, prompts: 1),
                allTime: ProjectAllTime(sessions: sessions, toolCalls: allCalls, tools: ["Bash": allCalls]))],
            sessions: [SessionStats(project: project, intervals: [Interval(kind: .working, start: t0.addingTimeInterval(-600), end: t0)],
                                    sessionId: "s-\(host)", agent: "\(host)/a")],
            week: WeekStats(days: ["2027-01-09", "2027-01-10", "2027-01-11", "2027-01-12", "2027-01-13", "2027-01-14", "2027-01-15"], hourly: week),
            phone: PhoneStats(
                today: PhoneCounts(prompts: 1, answers: answers, images: images, started: 0, closed: closed, quickestAnswerMs: quickest),
                allTime: PhoneCounts(prompts: 3, answers: answers, images: images, started: 1, closed: closed, quickestAnswerMs: quickest)),
            records: StatRecords(
                busiestDay: DayCount(date: "2027-01-0\(busiest % 9 + 1)", toolCalls: busiest),
                longestTurn: TurnRecord(date: "2027-01-02", minutes: turn),
                mostOfOneTool: ToolDay(date: "2027-01-03", tool: "Bash", count: oneTool),
                mostWorkingAtOnce: atOnce.map { Concurrency(at: t0, count: $0) }))
    }

    let linuxbox = fx(host: "linuxbox", sessions: 10, allCalls: 100, today: 5, answers: 2, images: 1,
                    quickest: 4000, busiest: 50, turn: 20, oneTool: 30, atOnce: 3, hour: 9)
    let macbook = fx(host: "macbook", sessions: 7, allCalls: 40, today: 8, answers: 5, images: 0,
                    quickest: 2500, busiest: 80, turn: 90, oneTool: 12, atOnce: 7, hour: 9, since: -86_400)

    func two() -> CombinedStats {
        StatsCombine.combine([StatsSource(name: "linuxbox", stats: linuxbox), StatsSource(name: "macbook", stats: macbook)])
    }

    @Test func countsAddUp() throws {
        let s = try #require(two().stats)
        let h = Herder(s)
        #expect(h.sessions == 17 && h.toolCalls == 140 && h.answers == 7 && h.photos == 1)
        let t = TodayTotals(s)
        #expect(t.toolCalls == 13 && t.workedMinutes == 60 && t.prompts == 2 && t.answers == 7)
        #expect(t.sessionsWorked == 2)
    }

    @Test func highestAndLowest() throws {
        let s = try #require(two().stats)
        #expect(s.records.busiestDay?.toolCalls == 80)
        #expect(s.records.longestTurn?.minutes == 90)
        #expect(s.records.mostOfOneTool?.count == 30)
        #expect(Herder(s).quickestAnswerMs == 2500)
        #expect(TodayTotals(s).quickestAnswerMs == 2500)
        // The longest history, the earliest start.
        #expect(Herder(s).since == macbook.dataSince)
    }

    @Test func peakIsTheHighestSingleComputerNamed() throws {
        let c = two()
        #expect(c.stats?.records.mostWorkingAtOnce?.count == 7)  // never 3 + 7
        #expect(c.peakOn == "macbook")
        let line = Records.lines(c.stats, peakOn: c.peakOn).first { $0.label == "most at once" }
        #expect(line?.value == "7 · on macbook")
        // One computer: no name next to it.
        #expect(Records.lines(linuxbox).first { $0.label == "most at once" }?.value == "3")
    }

    @Test func emptyRecordsHaveNoDateWithSeveralToo() throws {
        let empty = Stats(generatedAt: linuxbox.generatedAt, timeZone: linuxbox.timeZone, today: linuxbox.today,
                          observedSince: linuxbox.observedSince, projects: linuxbox.projects, sessions: [],
                          week: linuxbox.week, phone: linuxbox.phone, records: StatRecords())
        let c = StatsCombine.combine([StatsSource(name: "linuxbox", stats: empty), StatsSource(name: "macbook", stats: nil, gap: .unreachable)])
        #expect(Records.lines(c.stats, peakOn: c.peakOn).allSatisfy { $0.value == "—" && $0.date == nil })
        // A record that is there keeps its date.
        #expect(Records.lines(two().stats).allSatisfy { $0.date != nil })
    }

    @Test func peakWhenOnlyOneHasOne() {
        let quiet = Self.fx(host: "mybox", atOnce: nil)
        let c = StatsCombine.combine([StatsSource(name: "mybox", stats: quiet), StatsSource(name: "linuxbox", stats: linuxbox)])
        #expect(c.peakOn == "linuxbox" && c.stats?.records.mostWorkingAtOnce?.count == 3)
    }

    @Test func sameProjectOnTwoComputersStaysTwo() throws {
        let s = try #require(two().stats)
        #expect(s.projects.map(\.project) == ["pocketfold", "pocketfold"])
        #expect(s.projects.map(\.allTime.sessions) == [10, 7])
        // Tower's strips compare against the busiest single hour of any project, not a sum.
        #expect(Tower.peak(s) == 8)
    }

    @Test func daysAddUpByEachComputersOwnDay() throws {
        let s = try #require(two().stats)
        #expect(s.week.hourly[6][9] == 13)
        #expect(s.week.days.last == "2027-01-15")
        #expect(Timeline.heat(s)?.count == 7)
        #expect(Timeline.toolMix(s)?.first?.count == 13)
    }

    @Test func timelineHasEveryComputersSessions() throws {
        let s = try #require(two().stats)
        let axis = Timeline.axis(s, now: Self.t0)
        let lanes = Timeline.lanes(s, agents: [], axis: axis, now: Self.t0)
        #expect(Set(lanes.map(\.id)) == ["s-linuxbox", "s-macbook"])
    }

    @Test func weeksLineUpByDate() {
        let a = WeekStats(days: ["2027-01-14", "2027-01-15"], hourly: [[1] + Array(repeating: 0, count: 23), [2] + Array(repeating: 0, count: 23)])
        let b = WeekStats(days: ["2027-01-15"], hourly: [[10] + Array(repeating: 0, count: 23)])
        let old = WeekStats(days: ["2026-11-15"], hourly: [[99] + Array(repeating: 0, count: 23)])
        let w = StatsCombine.addWeeks([a, b])
        #expect(w.days == ["2027-01-14", "2027-01-15"])
        #expect(w.hourly.map { $0[0] } == [1, 12])
        // Never more than seven dates: the latest ones.
        let eight = WeekStats(days: (8...15).map { String(format: "2027-01-%02d", $0) }, hourly: Array(repeating: Array(repeating: 1, count: 24), count: 8))
        #expect(StatsCombine.addWeeks([eight, old]).days.first == "2027-01-09")
        #expect(StatsCombine.addWeeks([eight, old]).days.count == 7)
    }

    @Test func lanesCarryTheirComputer() throws {
        let c = two()
        let axis = Timeline.axis(c.stats, now: Self.t0)
        let lanes = Timeline.lanes(c.each, agents: [], axis: axis, now: Self.t0)
        #expect(lanes.map(\.id).sorted() == ["linuxbox/s-linuxbox", "macbook/s-macbook"])
        #expect(lanes.map(\.title).sorted() == ["pocketfold · linuxbox · closed", "pocketfold · macbook · closed"])
        // One computer: as before.
        #expect(Timeline.lanes(linuxbox, agents: [], axis: axis, now: Self.t0).map(\.title) == ["pocketfold · closed"])
    }

    @Test func medalsFromEitherComputer() {
        // CLEAN SWEEP needs five closes on one computer: 3 + 3 is not it.
        let a = Self.fx(host: "linuxbox", closed: 3), b = Self.fx(host: "macbook", closed: 3)
        let split = StatsCombine.combine([StatsSource(name: "linuxbox", stats: a), StatsSource(name: "macbook", stats: b)])
        #expect(!split.earned(.cleanSweep))
        #expect(split.stats?.phone.allTime.closed == 6)  // the count itself still adds up
        let c = StatsCombine.combine([StatsSource(name: "linuxbox", stats: a), StatsSource(name: "macbook", stats: Self.fx(host: "macbook", closed: 5))])
        #expect(c.earned(.cleanSweep))
        // SHEPHERD (five at once) from macbook alone; SNAPSHOT from linuxbox alone.
        #expect(two().earned(.shepherd) && two().earned(.snapshot))
        #expect(!StatsCombine.combine([StatsSource(name: "linuxbox", stats: linuxbox)]).earned(.shepherd))
    }

    @Test func oneWithNoStatsYet() throws {
        let c = StatsCombine.combine([StatsSource(name: "linuxbox", stats: linuxbox), StatsSource(name: "macbook", stats: nil, gap: .loading)])
        #expect(try #require(c.stats).projects.count == 1)
        #expect(Herder(c.stats).sessions == 10)  // only what's there
        #expect(c.withoutLine == "without macbook (loading)")
        #expect(!c.counting)
    }

    @Test func oneOffline() {
        let c = StatsCombine.combine([StatsSource(name: "linuxbox", stats: linuxbox), StatsSource(name: "macbook", stats: nil, gap: .unreachable)])
        #expect(Herder(c.stats).sessions == 10)
        #expect(c.peakOn == "linuxbox")
        #expect(c.withoutLine == "without macbook (can't be reached)")
    }

    @Test func severalMissing() {
        let c = StatsCombine.combine([
            StatsSource(name: "linuxbox", stats: linuxbox),
            StatsSource(name: "macbook", stats: nil, gap: .unreachable),
            StatsSource(name: "mybox", stats: nil, gap: .olderBackend),
        ])
        #expect(c.withoutLine == "without macbook (can't be reached), mybox (older backend)")
    }

    @Test func noneHasStats() {
        let c = StatsCombine.combine([StatsSource(name: "linuxbox", stats: nil, gap: .counting), StatsSource(name: "macbook", stats: nil, gap: .counting)])
        #expect(c.stats == nil && c.counting && c.each.isEmpty)
        #expect(Herder(c.stats).sessions == nil)  // `—`, never zero
        let mixed = StatsCombine.combine([StatsSource(name: "linuxbox", stats: nil, gap: .counting), StatsSource(name: "macbook", stats: nil, gap: .unreachable)])
        #expect(!mixed.counting)
    }

    @Test func oneComputerIsItsOwnNumbers() {
        let c = StatsCombine.combine([StatsSource(name: "linuxbox", stats: linuxbox)])
        #expect(c.stats == linuxbox)
        #expect(c.withoutLine == nil)
    }

    @Test @MainActor func appWithOneComputerAsBefore() {
        let app = AppModel(hosts: [ServerConfig(host: "linuxbox.ts.net")!])
        #expect(app.stats == nil && !app.statsCounting)
        #expect(app.combinedStats.peakOn == nil)
    }

    @Test @MainActor func appWithTwoListsWhatsMissing() {
        let app = AppModel(hosts: [ServerConfig(host: "linuxbox.ts.net")!, ServerConfig(host: "macbook.ts.net")!])
        #expect(app.stats == nil)
        #expect(app.combinedStats.withoutLine == "without linuxbox (loading), macbook (loading)")
    }
}
