import Foundation

/// The demo computer's `GET /v0/stats` (docs/design.md section 19): a week of made-up history for
/// `garden-notes`, made relative to now so Party, Tower and Timeline show today. In UTC. The
/// counts follow from the sessions' working and waiting times, so the overviews agree.
enum DemoHistory {
    /// One session's times today, in minutes before now. `end` nil: still going on.
    private struct Span {
        let kind: String
        let from: Int
        let to: Int?
    }

    /// The five demo sessions, and one closed earlier today.
    private static let sessions: [(agent: String?, worktree: String?, spans: [Span])] = [
        ("demo-layout", nil, [Span(kind: "working", from: 160, to: 131), Span(kind: "waiting", from: 131, to: 127),
                              Span(kind: "working", from: 127, to: 95), Span(kind: "working", from: 40, to: 12)]),
        ("demo-reminders", nil, [Span(kind: "working", from: 90, to: 60), Span(kind: "working", from: 35, to: 2),
                                 Span(kind: "waiting", from: 1, to: nil)]),
        ("demo-upload", nil, [Span(kind: "working", from: 75, to: 48), Span(kind: "waiting", from: 48, to: 45),
                              Span(kind: "working", from: 30, to: nil)]),
        ("demo-lead", nil, [Span(kind: "working", from: 95, to: 80), Span(kind: "waiting", from: 80, to: 78),
                            Span(kind: "working", from: 78, to: 70), Span(kind: "working", from: 15, to: 6)]),
        ("demo-builder", "seed-swap", [Span(kind: "working", from: 78, to: 50), Span(kind: "working", from: 44, to: nil)]),
        (nil, nil, [Span(kind: "working", from: 240, to: 205), Span(kind: "waiting", from: 205, to: 200),
                    Span(kind: "working", from: 200, to: 178)]),
    ]

    /// How the day's tool calls split, by tool.
    private static let mix: [(String, Double)] = [("Read", 0.31), ("Edit", 0.25), ("Bash", 0.26), ("Grep", 0.1), ("Write", 0.08)]

    /// Tool calls per hour on the six days before today, from 00:00 UTC.
    private static func pastDay(_ k: Int) -> [Int] {
        let shape = [0, 0, 0, 0, 0, 0, 0, 0, 6, 22, 34, 28, 9, 4, 25, 38, 31, 18, 7, 0, 0, 0, 0, 0]
        let scale = [0.6, 1.0, 0.3, 1.35, 0.9, 1.1][k]
        return shape.map { Int((Double($0) * scale).rounded()) }
    }

    static func stats(now: Date, started: Date) -> [String: Any] {
        let cal = calendar
        let minute: (Int) -> Date = { now.addingTimeInterval(-Double($0) * 60) }
        let startOfToday = cal.startOfDay(for: now)

        // Today's tool calls per hour: about one call per working minute and a half.
        var working = Array(repeating: 0, count: 24)
        var worked = 0, waited = 0
        for session in sessions {
            for span in session.spans {
                let minutes = span.from - (span.to ?? 0)
                if span.kind == "working" { worked += minutes } else { waited += minutes }
                guard span.kind == "working" else { continue }
                for m in stride(from: span.from, to: span.to ?? 0, by: -1) {
                    let at = minute(m)
                    guard at >= startOfToday else { continue }
                    working[cal.component(.hour, from: at)] += 1
                }
            }
        }
        let today = working.map { Int((Double($0) / 1.5).rounded()) }
        let todayTotal = today.reduce(0, +)
        let toolCalls = Dictionary(uniqueKeysWithValues: mix.map { ($0.0, Int((Double(todayTotal) * $0.1).rounded())) })

        let days = (0..<7).map { day(cal.date(byAdding: .day, value: $0 - 6, to: now)!) }
        let hourly = (0..<6).map(pastDay) + [today]
        let totals = hourly.map { $0.reduce(0, +) }
        let best = totals.indices.max { totals[$0] < totals[$1] }!
        let allTime = 1612 + todayTotal

        let intervals: [[String: Any]] = sessions.enumerated().map { i, session in
            var entry: [String: Any] = [
                "project": DemoBackend.project,
                "session_id": "demo-session-\(i + 1)",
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
            "data_since": stamp(cal.date(byAdding: .day, value: -19, to: now)!),
            "observed_since": stamp(started.addingTimeInterval(-6 * 3600)),
            "projects": [[
                "project": DemoBackend.project,
                "today": ["tool_calls": toolCalls, "hourly": today, "worked_minutes": worked,
                          "waited_minutes": waited, "prompts": 14],
                "all_time": [
                    "sessions": 23, "tool_calls": allTime,
                    "tools": Dictionary(uniqueKeysWithValues: mix.map { ($0.0, Int((Double(allTime) * $0.1).rounded())) }),
                    "best_day": ["date": days[best], "tool_calls": totals[best]],
                    "first_activity": stamp(cal.date(byAdding: .day, value: -19, to: now)!),
                    "last_activity": stamp(now),
                ] as [String: Any],
            ] as [String: Any]],
            "sessions": intervals,
            "week": ["days": days, "hourly": hourly],
            "phone": [
                "today": ["prompts": 3, "answers": 2, "images": 1, "started": 1, "closed": 0, "quickest_answer_ms": 4200],
                "all_time": ["prompts": 58, "answers": 41, "images": 9, "started": 11, "closed": 6, "quickest_answer_ms": 2100],
                "first_answer_at": stamp(cal.date(byAdding: .day, value: -17, to: now)!),
                "first_image_at": stamp(cal.date(byAdding: .day, value: -9, to: now)!),
            ] as [String: Any],
            "records": [
                "busiest_day": ["date": days[best], "tool_calls": totals[best]],
                "longest_turn": ["date": days[5], "minutes": 38],
                "most_of_one_tool": ["date": days[best], "tool": "Bash", "count": Int(Double(totals[best]) * 0.4)],
                "most_working_at_once": ["at": stamp(cal.date(byAdding: .hour, value: -51, to: now)!), "count": 4],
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
