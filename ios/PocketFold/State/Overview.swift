import Foundation

// Pure logic for the iPad overview (docs/design.md section 14). Live state comes from
// `/v0/agents`; numbers come from `/v0/stats` and are nil (shown as `—`) without it.

/// One project on one computer as a party member.
struct PartyMember: Identifiable, Equatable, Sendable {
    let project: String
    /// The computer's host ("" for ids without one), and its name when computers are labelled.
    var host: String = ""
    var computer: String? = nil
    /// Its sessions open in herdr.
    let agents: [Agent]
    let state: MemberState
    /// Sessions over all time.
    let level: Int?
    /// Today's tool calls against its best day, 0...1.
    let activity: Double?
    /// Its part of today's tool calls across all projects, 0...1.
    let share: Double?
    /// Its most used tools over all time, at most four.
    let moves: [Move]?

    var id: String { host.isEmpty ? project : "\(host)/\(project)" }

    /// The project, with the computer when computers are labelled: `pocketfold · linuxbox`.
    var title: String { computer.map { "\(project) · \($0)" } ?? project }
}

struct Move: Equatable, Sendable {
    let label: String
    let count: Int
}

/// The state line under the portrait.
enum MemberState: Equatable, Sendable {
    case waiting(Int), working(Int), ready(Int), resting(days: Int), unknown(Int)

    var text: String {
        switch self {
        case .waiting(let n): "\(n) waiting"
        case .working(let n): "\(n) working"
        case .ready(let n): "\(n) ready"
        case .resting(let days): "resting · \(days)d"
        case .unknown(let n): "\(n) unknown"
        }
    }

    var needsYou: Bool {
        if case .waiting = self { return true }
        return false
    }

    /// The badge's corner mark, like home rows: `!` waiting, `…` working, `z` ready, `-` else.
    var mark: String {
        switch self {
        case .waiting: "!"
        case .working: "…"
        case .ready: "z"
        case .resting, .unknown: "-"
        }
    }
}

enum Overview {
    /// The party: one member per project with a session open in herdr. Waiting projects first
    /// (longest wait first), then working ones, then the rest; within those, latest activity first.
    static func party(_ agents: [Agent], waitingSince: [String: Date], stats: Stats?, now: Date) -> [PartyMember] {
        party(agents, waitingSince: waitingSince, stats: { _ in stats }, label: { _ in nil }, now: now)
    }

    /// One member per project per computer: the same project on two computers stays two members,
    /// each with its own computer's numbers. SHARE is against today's calls on every computer, and
    /// `—` while any computer's numbers are missing.
    static func party(
        _ agents: [Agent], waitingSince: [String: Date], stats: (String) -> Stats?,
        label: (String) -> String?, now: Date
    ) -> [PartyMember] {
        struct Key: Hashable { let host: String, project: String }
        let byProject = Dictionary(grouping: agents) { Key(host: HostID.host(of: $0.id) ?? "", project: $0.project) }
        let hostStats = Set(byProject.keys.map(\.host)).map(stats)
        let todayTotal: Int? = hostStats.contains { $0 == nil } ? nil
            : hostStats.compactMap { $0 }.reduce(0) { $0 + $1.projects.reduce(0) { $0 + $1.today.totalToolCalls } }
        let members = byProject.map { key, sessions in
            let project = key.project
            let s = stats(key.host)?.projects.first { $0.project == project }
            return PartyMember(
                project: project,
                host: key.host,
                computer: label(key.host),
                agents: sessions,
                state: state(sessions, now: now),
                level: s?.allTime.sessions,
                activity: s.map(activity),
                share: s.flatMap { s in todayTotal.map { share(s.today.totalToolCalls, of: $0) } },
                moves: s.map { moves($0.allTime.tools) })
        }
        return members.sorted { a, b in
            let ra = rank(a), rb = rank(b)
            if ra != rb { return ra < rb }
            if ra == 0 {
                let wa = longestWait(a.agents, waitingSince), wb = longestWait(b.agents, waitingSince)
                if wa != wb { return (wa ?? .distantFuture) < (wb ?? .distantFuture) }
            }
            let la = latest(a.agents), lb = latest(b.agents)
            if la != lb { return (la ?? .distantPast) > (lb ?? .distantPast) }
            return a.project != b.project ? a.project < b.project : a.host < b.host
        }
    }

    private static func rank(_ m: PartyMember) -> Int {
        switch m.state {
        case .waiting: 0
        case .working: 1
        default: 2
        }
    }

    static func state(_ sessions: [Agent], now: Date) -> MemberState {
        let waiting = sessions.filter { $0.status == .blocked }.count
        if waiting > 0 { return .waiting(waiting) }
        let working = sessions.filter { $0.status == .working }.count
        if working > 0 { return .working(working) }
        let ready = sessions.filter { $0.status == .idle || $0.status == .done }.count
        if ready > 0, let last = latest(sessions) {
            let days = Int(now.timeIntervalSince(last) / 86_400)
            if days >= 1 { return .resting(days: days) }
        }
        return ready > 0 ? .ready(ready) : .unknown(sessions.count)
    }

    /// The session a tap on a project opens: the longest-waiting one, else the most recently
    /// active working one, else the most recently active.
    static func target(_ sessions: [Agent], waitingSince: [String: Date]) -> Agent? {
        let waiting = sessions.filter { $0.status == .blocked }
        if !waiting.isEmpty {
            return waiting.min { (waitingSince[$0.id] ?? .distantFuture) < (waitingSince[$1.id] ?? .distantFuture) }
        }
        let working = sessions.filter { $0.status == .working }
        return mostRecent(working.isEmpty ? sessions : working)
    }

    /// The phone card's state: for a waiting project what is asked and for how long
    /// (`wants Bash · 1m`), else the state line.
    static func phoneStatus(_ member: PartyMember, pendings: [String: Pending], waitingSince: [String: Date], now: Date) -> String {
        guard member.state.needsYou, let target = target(member.agents, waitingSince: waitingSince) else {
            return member.state.text
        }
        let asked = pendings[target.id].flatMap(PendingSummary.headline) ?? "needs you"
        guard let since = waitingSince[target.id] else { return asked }
        return "\(asked) · \(Age.short(since: since, now: now))"
    }

    static func activity(_ s: ProjectStats) -> Double {
        let best = s.allTime.bestDay?.toolCalls ?? 0
        guard best > 0 else { return 0 }
        return min(1, Double(s.today.totalToolCalls) / Double(best))
    }

    static func share(_ part: Int, of total: Int) -> Double {
        total > 0 ? Double(part) / Double(total) : 0
    }

    /// Tools grouped by their chat label (Edit and MultiEdit are both EDIT), most used first.
    static func moves(_ tools: [String: Int], limit: Int = 4) -> [Move] {
        var byLabel: [String: Int] = [:]
        for (tool, n) in tools where n > 0 { byLabel[ToolRow.label(tool), default: 0] += n }
        return byLabel.map { Move(label: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.label < $1.label }
            .prefix(limit)
            .map { $0 }
    }

    private static func latest(_ sessions: [Agent]) -> Date? {
        sessions.compactMap(\.lastActivity).max()
    }

    private static func longestWait(_ sessions: [Agent], _ waitingSince: [String: Date]) -> Date? {
        sessions.compactMap { waitingSince[$0.id] }.min()
    }

    private static func mostRecent(_ sessions: [Agent]) -> Agent? {
        sessions.max { ($0.lastActivity ?? .distantPast) < ($1.lastActivity ?? .distantPast) }
    }
}

/// The herder card's all-time numbers; each is nil without stats.
struct Herder: Equatable, Sendable {
    var since: Date?
    var sessions: Int?
    var toolCalls: Int?
    var answers: Int?
    var photos: Int?
    var quickestAnswerMs: Int?

    init(_ stats: Stats?) {
        guard let stats else { return }
        since = stats.dataSince
        sessions = stats.projects.reduce(0) { $0 + $1.allTime.sessions }
        toolCalls = stats.projects.reduce(0) { $0 + $1.allTime.toolCalls }
        answers = stats.phone.allTime.answers
        photos = stats.phone.allTime.images
        quickestAnswerMs = stats.phone.allTime.quickestAnswerMs
    }
}

/// Milestones, computed from the backend's counts. All locked without stats.
enum Medal: CaseIterable, Sendable {
    case firstAnswer, nightOwl, centurion, shepherd, snapshot, quickDraw, marathon, cleanSweep

    var glyph: String {
        switch self {
        case .firstAnswer: "A"
        case .nightOwl: "z"
        case .centurion: "100"
        case .shepherd: "5"
        case .snapshot: "▣"
        case .quickDraw: "!"
        case .marathon: "2h"
        case .cleanSweep: "×5"
        }
    }

    var name: String {
        switch self {
        case .firstAnswer: "FIRST A"
        case .nightOwl: "NIGHT OWL"
        case .centurion: "CENTURION"
        case .shepherd: "SHEPHERD"
        case .snapshot: "SNAPSHOT"
        case .quickDraw: "QUICK DRAW"
        case .marathon: "MARATHON"
        case .cleanSweep: "CLEAN SWEEP"
        }
    }

    /// How to earn it, for VoiceOver and the pointer hover.
    var rule: String {
        switch self {
        case .firstAnswer: "Answer a prompt from Pocket."
        case .nightOwl: "Claude worked between midnight and 4 this week."
        case .centurion: "100 calls of one tool in one day."
        case .shepherd: "Five sessions working at once."
        case .snapshot: "Send a photo from Pocket."
        case .quickDraw: "Answer within 10 seconds."
        case .marathon: "A turn of two hours or more."
        case .cleanSweep: "Close five sessions from Pocket."
        }
    }

    func earned(_ stats: Stats?) -> Bool {
        guard let stats else { return false }
        let phone = stats.phone.allTime
        let records = stats.records
        switch self {
        case .firstAnswer: return phone.answers >= 1
        case .nightOwl: return stats.week.hourly.contains { $0.prefix(4).contains { $0 > 0 } }
        case .centurion: return (records.mostOfOneTool?.count ?? 0) >= 100
        case .shepherd: return (records.mostWorkingAtOnce?.count ?? 0) >= 5
        case .snapshot: return phone.images >= 1
        case .quickDraw: return phone.quickestAnswerMs.map { $0 <= 10_000 } ?? false
        case .marathon: return (records.longestTurn?.minutes ?? 0) >= 120
        case .cleanSweep: return phone.closed >= 5
        }
    }
}

/// How the overview writes its numbers. `—` for a number that needs stats.
enum StatFormat {
    static let none = "—"

    static func count(_ n: Int?) -> String {
        n.map { $0.formatted(.number.grouping(.automatic)) } ?? none
    }

    /// Short counts for the phone's herder strip: `107`, `9,870` → `9.8k` (rounded down), `13.6k`, `136k`.
    static func compact(_ n: Int?) -> String {
        guard let n else { return none }
        if n < 1000 { return "\(n)" }
        if n < 100_000 {
            let k = (Double(n) / 100).rounded(.down) / 10
            return k == k.rounded() ? "\(Int(k))k" : String(format: "%.1fk", k)
        }
        return "\(n / 1000)k"
    }

    static func percent(_ v: Double?) -> String {
        v.map { "\(Int(($0 * 100).rounded()))%" } ?? none
    }

    /// `1.9s`, `14s`, `2m 05s`.
    static func duration(ms: Int?) -> String {
        guard let ms else { return none }
        if ms < 10_000 { return String(format: "%.1fs", Double(ms) / 1000) }
        let s = ms / 1000
        return s < 60 ? "\(s)s" : String(format: "%dm %02ds", s / 60, s % 60)
    }

    /// A local date in the PC's zone, `2026-10-25`.
    static func day(_ date: Date?, timeZone: String?) -> String {
        guard let date else { return none }
        var style = Date.ISO8601FormatStyle().year().month().day()
        style.timeZone = timeZone.flatMap(TimeZone.init(identifier:)) ?? .current
        return date.formatted(style)
    }
}
