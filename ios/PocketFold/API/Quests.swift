import Foundation

// Quests: a team of sessions steered as one unit (docs/quests.md, api-requests item 8).
// Schemas `Quest`, `StartQuestRequest` and friends in docs/api/openapi.json; research and limits
// in docs/research/quests.md. This file is the only place that knows the wire shape. Fields the app
// can do without are optional, so a newer backend doesn't break it. A backend without quests
// answers 404 on `GET /v0/quests`, and the app then hides every quest entry point.

struct Quest: Decodable, Identifiable, Equatable, Sendable {
    var id: String
    let project: String
    let goal: String
    /// `brief | underway | review | done` from the backend; `.party` is the app's form step.
    var stage: QuestStage? = nil
    /// The leader's progress line, e.g. "switch done, card list next".
    var line: String? = nil
    var createdAt: Date? = nil
    var briefAgreedAt: Date? = nil
    /// Set once closed: its members are gone. Closed quests stay in the list for 24 h.
    var closedAt: Date? = nil
    /// The party as formed, leader included.
    var roles: [QuestRole]? = nil
    /// Since the quest started, over all members and their subagents.
    var stats: QuestStats? = nil

    var party: [QuestRole] { roles ?? [] }
    var isOpen: Bool { closedAt == nil }
}

enum QuestStage: String, Decodable, Sendable, CaseIterable {
    case party, brief, underway, review, done, unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = QuestStage(rawValue: raw) ?? .unknown
    }

    /// The progress line's steps, in order. PARTY is forming it in the app, so a started quest has
    /// always done it.
    static let steps: [QuestStage] = [.party, .brief, .underway, .review, .done]
}

struct QuestRole: Decodable, Equatable, Sendable {
    enum State: String, Decodable, Sendable {
        case notStarted = "not_started", live, gone, unknown

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = State(rawValue: raw) ?? .unknown
        }
    }

    let name: String
    var summary: String? = nil
    var leads: Bool? = nil
    var state: State? = nil
    /// The member's session while it is open in herdr.
    var agent: String? = nil

    var isLeader: Bool { leads ?? false }
}

struct QuestStats: Decodable, Equatable, Sendable {
    let toolCalls: Int
    let workedMinutes: Int
    let waitedMinutes: Int
}

struct QuestList: Decodable, Sendable {
    let quests: [Quest]
}

/// On `/v0/agents`: which quest a session belongs to, and as what.
struct AgentQuest: Decodable, Equatable, Sendable {
    var id: String
    var goal: String? = nil
    var stage: QuestStage? = nil
}

struct AgentRole: Decodable, Equatable, Sendable {
    let name: String
    var leads: Bool? = nil
}

/// `StartQuestRequest`. The form checks the same limits as the backend (`QuestLimits`).
struct NewQuestRequest: Encodable, Equatable, Sendable {
    struct Role: Encodable, Equatable, Sendable {
        let name: String
        let summary: String
        let leads: Bool
    }

    let project: String
    let goal: String
    let roles: [Role]
}

/// The backend's limits for a new quest, checked in the form before sending.
enum QuestLimits {
    static let goal = 1...200
    static let roles = 1...5
    static let name = 1...16
    static let summary = 1...300

    /// Letters, digits, spaces, `-` and `_`.
    static func validName(_ name: String) -> Bool {
        name.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || " -_".unicodeScalars.contains($0) }
    }
}

/// What starting a quest returns: the quest and its leader, the only member running at first.
struct StartedQuest: Decodable, Sendable {
    let quest: Quest
    var leader: Agent? = nil
}

extension APIClient {
    /// Open quests, then those closed in the last 24 hours. 404 from a backend without quests.
    func quests() async throws -> [Quest] {
        try await getJSON(QuestList.self, ["quests"]).quests
    }

    /// Starts the leader only, in manual mode. It starts the members once the brief is agreed.
    func startQuest(_ request: NewQuestRequest) async throws -> StartedQuest {
        let data = try await sendJSON("POST", ["quests"], body: request, timeout: 60)
        return try decode(StartedQuest.self, from: data)
    }

    /// BRIEF OK: the backend sends the leader the fixed message and moves the quest to `underway`.
    /// 409 `wrong_stage` when it was already agreed.
    func briefOK(_ id: String) async throws {
        _ = try await sendJSON("POST", ["quests", try local(id), "brief-ok"], body: Optional<NewQuestRequest>.none)
    }

    /// Closes every member of the quest.
    func closeQuest(_ id: String) async throws {
        _ = try await sendJSON("DELETE", ["quests", try local(id)], body: Optional<NewQuestRequest>.none)
    }
}

/// How quest chats label messages the transcript shows as typed by a person.
enum QuestMessages {
    enum Label: Equatable, Sendable {
        /// The leader's prompt to a member, `[STRATEGIST] Build the switch first`.
        case role(String)
        /// The backend's note to the leader, `[quest] BUILDER is ready.`.
        case note
        /// Typed by the user.
        case plain
    }

    /// Splits off a quest prefix. `[NAME] ` counts only for a role of this quest.
    static func label(_ text: String, roles: [String]) -> (label: Label, body: String) {
        guard text.hasPrefix("["), let close = text.firstIndex(of: "]") else { return (.plain, text) }
        let name = String(text[text.index(after: text.startIndex)..<close])
        let body = String(text[text.index(after: close)...]).trimmingCharacters(in: .whitespaces)
        if name == "quest" { return (.note, body) }
        if let role = roles.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            return (.role(role.uppercased()), body)
        }
        return (.plain, text)
    }
}
