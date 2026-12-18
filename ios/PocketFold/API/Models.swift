import Foundation

// Wire types for API v0. `docs/api/openapi.json` is the contract; unknown enum values decode to
// `.unknown` so a newer backend doesn't break an older app.

enum AgentStatus: String, Decodable, Sendable {
    case idle, working, blocked, done, unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AgentStatus(rawValue: raw) ?? .unknown
    }
}

/// What a session may do without asking, read from its screen. `manual` is Claude Code's default.
enum PermissionMode: String, Decodable, Sendable {
    case manual, acceptEdits = "accept_edits", plan, auto, unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = PermissionMode(rawValue: raw) ?? .unknown
    }

    /// Lowercase label for subtitles and tags. Unknown includes sessions started with
    /// --dangerously-skip-permissions, so it is shown rather than hidden.
    var label: String {
        switch self {
        case .manual: "manual"
        case .acceptEdits: "accept edits"
        case .plan: "plan"
        case .auto: "auto"
        case .unknown: "mode ?"
        }
    }
}

struct Agent: Decodable, Sendable, Identifiable, Equatable {
    var id: String
    let title: String
    let project: String
    var status: AgentStatus
    let lastActivity: Date?
    let hasTranscript: Bool
    /// Nil from backends that predate it.
    var permissionMode: PermissionMode? = nil
    /// A Claude Code worktree of `project` (`<folder>/.claude/worktrees/<name>`): its name.
    var worktree: String? = nil
    /// Set when the session is a quest member (provisional, see API/Quests.swift).
    var quest: AgentQuest? = nil
    var role: AgentRole? = nil

    /// The project, with the worktree when there is one: `Event-Shop/cart-fix`.
    var place: String { worktree.map { "\(project)/\($0)" } ?? project }
}

struct AgentList: Decodable, Sendable {
    let agents: [Agent]
}

struct Message: Decodable, Sendable, Identifiable, Equatable {
    let id: String
    let timestamp: Date?
    let body: MessageBody
}

enum MessageBody: Decodable, Sendable, Equatable {
    case userText(String)
    case assistantText(String)
    /// `callID` pairs a call with its result; nil from backends that predate it.
    case toolCall(tool: String, summary: String, callID: String? = nil)
    case toolResult(tool: String, preview: String, truncated: Bool, isError: Bool, callID: String? = nil)
    case compactionDivider
    case unknown

    private enum CodingKeys: String, CodingKey {
        case kind, text, tool, summary, preview, truncated, isError, callId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "user_text":
            self = .userText(try c.decode(String.self, forKey: .text))
        case "assistant_text":
            self = .assistantText(try c.decode(String.self, forKey: .text))
        case "tool_call":
            self = .toolCall(
                tool: try c.decode(String.self, forKey: .tool),
                summary: try c.decode(String.self, forKey: .summary),
                callID: try c.decodeIfPresent(String.self, forKey: .callId))
        case "tool_result":
            self = .toolResult(
                tool: try c.decodeIfPresent(String.self, forKey: .tool) ?? "",
                preview: try c.decode(String.self, forKey: .preview),
                truncated: try c.decode(Bool.self, forKey: .truncated),
                isError: try c.decode(Bool.self, forKey: .isError),
                callID: try c.decodeIfPresent(String.self, forKey: .callId))
        case "compaction_divider":
            self = .compactionDivider
        default:
            self = .unknown
        }
    }
}

struct MessagePage: Decodable, Sendable {
    let messages: [Message]
    let nextBefore: String?
}

struct FullToolOutput: Decodable, Sendable {
    let id: String
    let text: String
}

struct PendingOption: Decodable, Sendable, Equatable, Identifiable {
    let number: Int
    let label: String
    var id: Int { number }
}

enum PendingKind: String, Decodable, Sendable {
    case permission, question, other, unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = PendingKind(rawValue: raw) ?? .unknown
    }
}

struct Pending: Decodable, Sendable, Equatable {
    let fingerprint: String
    let screen: String
    let options: [PendingOption]
    /// Parsed server-side; all three are nil when the screen couldn't be parsed. `tool` is only set
    /// for some permission prompts (Bash, Write, Edit). `subject` may span several lines.
    var kind: PendingKind? = nil
    var tool: String? = nil
    var subject: String? = nil
}

/// What the app may send for a waiting prompt. Deliberately no `approve`: the phone can't see which
/// option is highlighted, so it always names the option it means.
enum Answer: Sendable, Equatable {
    case option(Int)
    case dismiss
}

struct RespondRequest: Encodable, Sendable {
    let fingerprint: String
    let answer: Answer

    private enum CodingKeys: String, CodingKey { case fingerprint, action }
    private enum ActionKeys: String, CodingKey { case choice, number }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(fingerprint, forKey: .fingerprint)
        var action = c.nestedContainer(keyedBy: ActionKeys.self, forKey: .action)
        switch answer {
        case .option(let n):
            try action.encode("option", forKey: .choice)
            try action.encode(n, forKey: .number)
        case .dismiss:
            try action.encode("reject", forKey: .choice)
        }
    }
}

struct PromptRequest: Encodable, Sendable {
    let text: String
    /// Ids from `POST /v0/images`; nil is left out of the JSON.
    var images: [String]? = nil
    /// Only from the confirmed "Talk to BUILDER directly…": a quest member that doesn't lead is
    /// otherwise refused (409 `member_needs_direct`). Nil is left out.
    var direct: Bool? = nil
}

struct UploadedImage: Decodable, Sendable {
    let id: String
}

/// A folder from the backend's fixed list that new sessions can start in. The path stays on the
/// server; the app only ever sends the key.
struct Project: Decodable, Sendable, Identifiable, Equatable {
    let key: String
    var id: String { key }
}

struct ProjectList: Decodable, Sendable {
    let projects: [Project]
}

struct StartAgentRequest: Encodable, Sendable {
    let project: String
    let prompt: String?
    var images: [String]? = nil
}

struct StartedAgent: Decodable, Sendable {
    let agent: Agent
    /// False when there was no first prompt or it couldn't be submitted; the session runs either way.
    let promptSent: Bool
}

enum StreamEvent: Decodable, Sendable, Equatable {
    case agentsChanged
    case statusChanged(id: String, status: AgentStatus)
    case messagesAppended(id: String)
    /// A quest started, closed, or changed stage or line: refetch `/v0/quests`.
    case questsChanged
    case unknown

    private enum CodingKeys: String, CodingKey { case type, id, status }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "agents_changed":
            self = .agentsChanged
        case "status_changed":
            self = .statusChanged(
                id: try c.decode(String.self, forKey: .id),
                status: try c.decode(AgentStatus.self, forKey: .status))
        case "messages_appended":
            self = .messagesAppended(id: try c.decode(String.self, forKey: .id))
        case "quests_changed":
            self = .questsChanged
        default:
            self = .unknown
        }
    }
}

/// `GET /v0/info` (backend 0.1.3): the computer's own name and the backend's version. 404 from an
/// older backend, which the app takes as "no name, no version".
struct Info: Decodable, Sendable, Equatable {
    var name: String? = nil
    let version: String
}

struct APIErrorBody: Decodable, Sendable {
    let code: String
    let message: String
}

enum Wire {
    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .custom { decoder in
            let s = try decoder.singleValueContainer().decode(String.self)
            if let date = parseDate(s) { return date }
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "not RFC 3339"))
        }
        return d
    }

    static func parseDate(_ s: String) -> Date? {
        let withFraction = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return (try? withFraction.parse(s)) ?? (try? Date.ISO8601FormatStyle().parse(s))
    }
}
