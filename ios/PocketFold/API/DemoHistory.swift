import Foundation

/// A demo computer's `GET /v0/stats` (docs/design.md section 19): a week of made-up history,
/// made relative to now so Party, Tower and Timeline show today. In UTC. Today's counts follow from
/// the sessions' working and waiting times, so the overviews agree with the lists.
enum DemoHistory {
    /// One session's times today, in minutes before now. `to` nil: still going on.
    private struct Span {
        let kind: String
        let from: Int
        let to: Int?
    }

    private struct Session {
        let agent: String?
        let project: String
        var worktree: String? = nil
        let spans: [Span]
    }

    /// Each project's history before today: sessions and tool calls.
    private struct Past {
        let project: String
        let sessions: Int
        let toolCalls: Int
    }

    private static func work(_ from: Int, _ to: Int?) -> Span { Span(kind: "working", from: from, to: to) }
    private static func wait(_ from: Int, _ to: Int?) -> Span { Span(kind: "waiting", from: from, to: to) }

    /// Today's sessions per computer (closed ones without an agent).
    private static let today: [String: [Session]] = [
        "macbook": [
            Session(agent: "demo-layout", project: "garden-notes",
                    spans: [work(160, 131), wait(131, 127), work(127, 95), work(40, 12)]),
            Session(agent: "demo-reminders", project: "garden-notes", spans: [work(90, 60), work(35, 2), wait(1, nil)]),
            Session(agent: "demo-upload", project: "garden-notes", spans: [work(110, 75), wait(75, 72), work(72, 40)]),
            Session(agent: "demo-lead", project: "garden-notes", spans: [work(95, 80), wait(80, 78), work(78, 70), work(15, 6)]),
            Session(agent: "demo-builder", project: "garden-notes", worktree: "seed-swap", spans: [work(78, 50), work(44, nil)]),
            Session(agent: "demo-tides", project: "tide-log", spans: [work(170, 140), wait(140, 136), work(136, 125)]),
            Session(agent: nil, project: "garden-notes", spans: [work(240, 205), wait(205, 200), work(200, 178)]),
        ],
        "linuxbox": [
            Session(agent: "demo-arrivals", project: "bus-times", spans: [work(95, 60), wait(60, 57), work(57, nil)]),
            Session(agent: nil, project: "bus-times", spans: [work(300, 250), work(230, 205)]),
            Session(agent: nil, project: "sums", spans: [work(200, 182)]),
        ],
    ]

    private static let past: [String: [Past]] = [
        "macbook": [Past(project: "garden-notes", sessions: 23, toolCalls: 1612), Past(project: "tide-log", sessions: 9, toolCalls: 540),
                    Past(project: "coin-jar", sessions: 6, toolCalls: 388), Past(project: "quiet", sessions: 4, toolCalls: 201)],
        "linuxbox": [Past(project: "bus-times", sessions: 14, toolCalls: 930), Past(project: "sums", sessions: 11, toolCalls: 705),
                     Past(project: "tide-log", sessions: 3, toolCalls: 150)],
    ]

    /// How a day's tool calls split, by tool.
    private static let mix: [(String, Double)] = [("Read", 0.31), ("Edit", 0.25), ("Bash", 0.26), ("Grep", 0.1), ("Write", 0.08)]

    /// Tool calls per hour on the six days before today, from 00:00 UTC.
    private static func pastDay(_ k: Int, computer: String) -> [Int] {
        let shape = [0, 0, 0, 0, 0, 0, 0, 0, 6, 22, 34, 28, 9, 4, 25, 38, 31, 18, 7, 0, 0, 0, 0, 0]
        let scale = computer == "macbook" ? [0.6, 1.0, 0.3, 1.35, 0.9, 1.1][k] : [0.4, 0.2, 0.7, 0.5, 0.8, 0.3][k]
        return shape.map { Int((Double($0) * scale).rounded()) }
    }

    private static func split(_ total: Int) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: mix.map { ($0.0, Int((Double(total) * $0.1).rounded())) })
    }

    static func stats(computer: String, now: Date, started: Date) -> [String: Any] {
        let cal = calendar
        let minute: (Int) -> Date = { now.addingTimeInterval(-Double($0) * 60) }
        let startOfToday = cal.startOfDay(for: now)
        let sessions = today[computer] ?? []
        let pasts = past[computer] ?? []
        let macbook = computer == "macbook"

        // Per project: tool calls per hour today (about one call per working minute and a half),
        // worked and waited minutes.
        var hourly: [String: [Int]] = [:]
        var worked: [String: Int] = [:], waited: [String: Int] = [:]
        for session in sessions {
            var working = hourly[session.project] ?? Array(repeating: 0, count: 24)
            for span in session.spans {
                let minutes = span.from - (span.to ?? 0)
                if span.kind == "working" { worked[session.project, default: 0] += minutes } else { waited[session.project, default: 0] += minutes }
                guard span.kind == "working" else { continue }
                for m in stride(from: span.from, to: span.to ?? 0, by: -1) where minute(m) >= startOfToday {
                    working[cal.component(.hour, from: minute(m))] += 1
                }
            }
            hourly[session.project] = working
        }
        let todayCalls = hourly.mapValues { $0.map { Int((Double($0) / 1.5).rounded()) } }
        let todayRow = (0..<24).map { h in todayCalls.values.reduce(0) { $0 + $1[h] } }

        let days = (0..<7).map { day(cal.date(byAdding: .day, value: $0 - 6, to: now)!) }
        let week = (0..<6).map { pastDay($0, computer: computer) } + [todayRow]
        let totals = week.map { $0.reduce(0, +) }
        let best = totals.indices.max { totals[$0] < totals[$1] }!

        let projects: [[String: Any]] = pasts.map { past in
            let calls = todayCalls[past.project] ?? Array(repeating: 0, count: 24)
            let total = calls.reduce(0, +)
            let allTime = past.toolCalls + total
            return [
                "project": past.project,
                "today": ["tool_calls": split(total), "hourly": calls, "worked_minutes": worked[past.project] ?? 0,
                          "waited_minutes": waited[past.project] ?? 0, "prompts": total / 12],
                "all_time": [
                    "sessions": past.sessions, "tool_calls": allTime, "tools": split(allTime),
                    "best_day": ["date": days[best], "tool_calls": totals[best]],
                    "first_activity": stamp(cal.date(byAdding: .day, value: macbook ? -19 : -26, to: now)!),
                    "last_activity": stamp(now),
                ] as [String: Any],
            ] as [String: Any]
        }

        let intervals: [[String: Any]] = sessions.enumerated().map { i, session in
            var entry: [String: Any] = [
                "project": session.project,
                "session_id": "demo-\(computer)-\(i + 1)",
                "intervals": session.spans.map { span -> [String: Any] in
                    var interval: [String: Any] = ["kind": span.kind, "start": stamp(minute(span.from))]
                    if let to = span.to { interval["end"] = stamp(minute(to)) }
                    return interval
                },
            ]
            if let agent = session.agent { entry["agent"] = agent }
            if let worktree = session.worktree { entry["worktree"] = worktree }
            return entry
        }

        return [
            "generated_at": stamp(now),
            "time_zone": "UTC",
            "today": day(now),
            "data_since": stamp(cal.date(byAdding: .day, value: macbook ? -19 : -26, to: now)!),
            "observed_since": stamp(started.addingTimeInterval(-6 * 3600)),
            "projects": projects,
            "sessions": intervals,
            "week": ["days": days, "hourly": week],
            "phone": [
                "today": macbook
                    ? ["prompts": 3, "answers": 2, "images": 1, "started": 1, "closed": 0, "quickest_answer_ms": 4200]
                    : ["prompts": 1, "answers": 1, "images": 0, "started": 0, "closed": 0, "quickest_answer_ms": 6100],
                "all_time": macbook
                    ? ["prompts": 58, "answers": 41, "images": 9, "started": 11, "closed": 6, "quickest_answer_ms": 2100]
                    : ["prompts": 22, "answers": 17, "images": 2, "started": 4, "closed": 3, "quickest_answer_ms": 3300],
                "first_answer_at": stamp(cal.date(byAdding: .day, value: -17, to: now)!),
                "first_image_at": stamp(cal.date(byAdding: .day, value: -9, to: now)!),
            ] as [String: Any],
            "records": [
                "busiest_day": ["date": days[best], "tool_calls": totals[best]],
                "longest_turn": ["date": days[5], "minutes": macbook ? 38 : 26],
                "most_of_one_tool": ["date": days[best], "tool": "Bash", "count": Int(Double(totals[best]) * 0.4)],
                "most_working_at_once": ["at": stamp(cal.date(byAdding: .hour, value: -51, to: now)!), "count": macbook ? 4 : 2],
            ] as [String: Any],
        ]
    }

    // MARK: - Time, in UTC

    private static let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }()

    /// RFC 3339, as the backend writes it.
    static func stamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: TimeZone(identifier: "UTC")!))
    }

    /// `YYYY-MM-DD` in UTC.
    static func day(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: TimeZone(identifier: "UTC")!).year().month().day())
    }
}
