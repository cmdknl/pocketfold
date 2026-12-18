import Foundation

// `GET /v0/stats`: counts and times for the iPad overview, never message text. Schema `Stats` in
// `docs/api/openapi.json`; what the numbers mean and their limits in `docs/research/stats.md`.
// Kept in memory only, while the overview is visible. Fields the schema doesn't require are
// optional, so an older or newer backend gives `—` instead of an error.

struct Stats: Decodable, Sendable, Equatable {
    let generatedAt: Date
    /// IANA name of the PC's zone, e.g. `Europe/Amsterdam`. "Today" and the hours are in it.
    let timeZone: String
    /// Local date, `YYYY-MM-DD`.
    let today: String
    /// The oldest activity the numbers include (Claude Code deletes transcripts after 30 days).
    var dataSince: Date? = nil
    /// When the backend started: phone counts and live waits are known from here.
    let observedSince: Date
    let projects: [ProjectStats]
    var sessions: [SessionStats]
    let week: WeekStats
    let phone: PhoneStats
    let records: StatRecords
}

struct ProjectStats: Decodable, Sendable, Equatable {
    /// Named like `Agent.project`; worktrees count for their folder.
    let project: String
    let today: ProjectDay
    let allTime: ProjectAllTime
}

struct ProjectDay: Decodable, Sendable, Equatable {
    /// By tool name, subagents included.
    let toolCalls: [String: Int]
    /// Tool calls started in each local hour, 0 to 23.
    let hourly: [Int]
    let workedMinutes: Int
    let waitedMinutes: Int
    let prompts: Int

    var totalToolCalls: Int { toolCalls.values.reduce(0, +) }
}

struct ProjectAllTime: Decodable, Sendable, Equatable {
    let sessions: Int
    let toolCalls: Int
    /// By tool name.
    let tools: [String: Int]
    var bestDay: DayCount? = nil
    var firstActivity: Date? = nil
    var lastActivity: Date? = nil
}

struct DayCount: Decodable, Sendable, Equatable {
    let date: String
    let toolCalls: Int
}

struct SessionStats: Decodable, Sendable, Equatable {
    let project: String
    let intervals: [Interval]
    var sessionId: String? = nil
    /// Set while the session is open in herdr.
    var agent: String? = nil
    var worktree: String? = nil
}

struct Interval: Decodable, Sendable, Equatable {
    enum Kind: String, Decodable, Sendable {
        case working, waiting, unknown

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Kind(rawValue: raw) ?? .unknown
        }
    }

    let kind: Kind
    let start: Date
    /// Nil: still going on.
    var end: Date? = nil
}

struct WeekStats: Decodable, Sendable, Equatable {
    /// The last seven local dates, oldest first, ending today.
    let days: [String]
    /// Tool calls per local hour, one row of 24 per day.
    let hourly: [[Int]]
}

struct PhoneStats: Decodable, Sendable, Equatable {
    let today: PhoneCounts
    let allTime: PhoneCounts
    var firstAnswerAt: Date? = nil
    var firstImageAt: Date? = nil
}

/// What came from the phone, counted by the backend from its own requests. Starts at zero with
/// the backend build that added it.
struct PhoneCounts: Decodable, Sendable, Equatable {
    let prompts: Int
    let answers: Int
    let images: Int
    let started: Int
    let closed: Int
    /// From the backend seeing the session wait to the answer.
    var quickestAnswerMs: Int? = nil
}

struct StatRecords: Decodable, Sendable, Equatable {
    var busiestDay: DayCount? = nil
    var longestTurn: TurnRecord? = nil
    var mostOfOneTool: ToolDay? = nil
    var mostWorkingAtOnce: Concurrency? = nil
}

struct TurnRecord: Decodable, Sendable, Equatable {
    let date: String
    let minutes: Int
}

struct ToolDay: Decodable, Sendable, Equatable {
    let date: String
    let tool: String
    let count: Int
}

struct Concurrency: Decodable, Sendable, Equatable {
    let at: Date
    let count: Int
}
