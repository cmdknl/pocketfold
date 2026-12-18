import Foundation

// Pure logic for quests (docs/quests.md): grouping sessions into quest boxes, member lines and
// marks, membership, and the NEW QUEST form's rules.

/// One member of a quest as shown: its role, and its session once it runs.
struct QuestMember: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable { case waiting, working, ready, notStarted, gone, unknown }

    let role: String
    let leads: Bool
    let agent: Agent?
    let kind: Kind
    /// `wants Bash`, `working`, `waits for the brief`.
    let line: String

    var id: String { agent?.id ?? "role:\(role)" }
    /// The role's letter for its portrait.
    var letter: String { String(role.prefix(1)).uppercased() }
}

/// A quest as one box: the quest and its members, leader first.
struct QuestBox: Identifiable, Equatable, Sendable {
    let quest: Quest
    let members: [QuestMember]

    var id: String { quest.id }
    var leader: QuestMember? { members.first { $0.leads } }
    var needsYou: Bool { members.contains { $0.kind == .waiting } }

    /// The box's mark: `!` when a member waits on you, `…` while one works, else `z`.
    var mark: String {
        if needsYou { return "!" }
        if members.contains(where: { $0.kind == .working }) { return "…" }
        return "z"
    }
}

/// What a session is in a quest, for its chat and answer screens.
struct QuestMembership: Equatable, Sendable {
    let quest: Quest
    let role: String
    let leads: Bool
    /// The leader's session, when it runs, and its role.
    let leaderID: String?
    let leaderRole: String?
    /// Members with a running session, for CLOSE QUEST's confirmation.
    let running: Int
    /// The quest's role names, to recognise `[NAME] ` prompts in its chats.
    let roles: [String]

    /// `BUILDER · Party on iPhone`.
    var title: String { "\(role) · \(quest.goal)" }
}

enum Quests {
    /// Which session plays a role: the role's own `agent`, else a session that says it belongs to
    /// this quest in this role.
    private static func session(for role: QuestRole, in quest: Quest, agents: [Agent]) -> Agent? {
        if let id = role.agent, let agent = agents.first(where: { $0.id == id }) { return agent }
        return agents.first { $0.quest?.id == quest.id && $0.role?.name.caseInsensitiveCompare(role.name) == .orderedSame }
    }

    /// All sessions that belong to a quest. They show in their quest box, not loose on home.
    static func memberIDs(_ quests: [Quest], agents: [Agent]) -> Set<String> {
        let ids = Set(quests.map(\.id))
        var members = Set(agents.filter { $0.quest.map { ids.contains($0.id) } ?? false }.map(\.id))
        for quest in quests {
            for role in quest.party {
                if let agent = session(for: role, in: quest, agents: agents) { members.insert(agent.id) }
            }
        }
        return members
    }

    /// The quest boxes for home and Party: a quest with a member waiting on you first, then in the
    /// backend's order. Members in the party's order, leader first; sessions of the quest that
    /// aren't in its party come last, named by their own role.
    static func boxes(_ quests: [Quest], agents: [Agent], pendings: [String: Pending]) -> [QuestBox] {
        let boxes = quests.map { quest -> QuestBox in
            var used = Set<String>()
            var members = quest.party.map { role -> QuestMember in
                let agent = session(for: role, in: quest, agents: agents)
                if let agent { used.insert(agent.id) }
                return member(role.name, leads: role.isLeader, agent: agent, stage: quest.stage, pendings: pendings,
                              state: role.state)
            }
            for agent in agents where agent.quest?.id == quest.id && !used.contains(agent.id) {
                members.append(member(agent.role?.name ?? "MEMBER", leads: agent.role?.leads ?? false,
                                      agent: agent, stage: quest.stage, pendings: pendings))
            }
            let ordered = members.filter(\.leads) + members.filter { !$0.leads }
            return QuestBox(quest: quest, members: ordered)
        }
        return boxes.filter(\.needsYou) + boxes.filter { !$0.needsYou }
    }

    static func member(_ role: String, leads: Bool, agent: Agent?, stage: QuestStage?, pendings: [String: Pending],
                       state: QuestRole.State? = nil) -> QuestMember {
        let name = role.uppercased()
        guard let agent else {
            switch state {
            case .gone:
                return QuestMember(role: name, leads: leads, agent: nil, kind: .gone, line: "gone")
            case .live:
                // Started, but not in the agent list yet.
                return QuestMember(role: name, leads: leads, agent: nil, kind: .notStarted, line: "starting…")
            default:
                let early = stage == nil || stage == .party || stage == .brief
                return QuestMember(role: name, leads: leads, agent: nil, kind: .notStarted,
                                   line: early && !leads ? "waits for the brief" : "not started")
            }
        }
        switch agent.status {
        case .blocked:
            let asked = pendings[agent.id].flatMap(PendingSummary.headline) ?? "needs you"
            return QuestMember(role: name, leads: leads, agent: agent, kind: .waiting, line: asked)
        case .working:
            return QuestMember(role: name, leads: leads, agent: agent, kind: .working, line: leads ? "steering" : "working")
        case .idle, .done:
            return QuestMember(role: name, leads: leads, agent: agent, kind: .ready, line: "ready")
        case .unknown:
            return QuestMember(role: name, leads: leads, agent: agent, kind: .unknown, line: "unknown")
        }
    }

    /// The quest and role of a session, if it's a member.
    static func membership(_ agentID: String, boxes: [QuestBox]) -> QuestMembership? {
        for box in boxes {
            if let member = box.members.first(where: { $0.agent?.id == agentID }) {
                return QuestMembership(quest: box.quest, role: member.role, leads: member.leads,
                                       leaderID: box.leader?.agent?.id, leaderRole: box.leader?.role,
                                       running: box.members.filter { $0.agent != nil }.count,
                                       roles: box.members.map(\.role))
            }
        }
        return nil
    }

    /// The progress line: steps before the stage are done, the stage itself is current.
    static func progress(_ stage: QuestStage?) -> [(step: QuestStage, state: StepState)] {
        let current = stage.flatMap { QuestStage.steps.firstIndex(of: $0) }
        return QuestStage.steps.enumerated().map { i, step in
            guard let current else { return (step, .later) }
            return (step, i < current ? .done : i == current ? .now : .later)
        }
    }

    enum StepState: Equatable, Sendable { case done, now, later }

    /// BRIEF OK shows for the leader while the brief is being worked out, until it's agreed.
    static func showsBriefOK(_ membership: QuestMembership?) -> Bool {
        guard let membership, membership.leads else { return false }
        return membership.quest.stage == .brief && membership.quest.briefAgreedAt == nil
    }
}

// MARK: - The NEW QUEST form

struct RoleDraft: Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    var summary: String
    var leads: Bool

    init(id: UUID = UUID(), name: String, summary: String, leads: Bool = false) {
        self.id = id
        self.name = name
        self.summary = summary
        self.leads = leads
    }
}

struct QuestDraft: Equatable, Sendable {
    var project: String?
    var goal = ""
    var roles: [RoleDraft] = QuestDraft.defaultRoles()

    static func defaultRoles() -> [RoleDraft] {
        [
            RoleDraft(name: "STRATEGIST", summary: "Leads. Works out the brief with you, splits the work, starts and steers the others, reports progress.", leads: true),
            RoleDraft(name: "BUILDER", summary: "Builds what the brief describes, commits on the agreed branch, reports back to the leader."),
            RoleDraft(name: "REVIEWER", summary: "Reviews the builder's work against the brief and reports findings. Changes no code."),
        ]
    }

    var canAddRole: Bool { roles.count < QuestLimits.roles.upperBound }

    mutating func addRole() {
        guard canAddRole else { return }
        var n = roles.count + 1
        while roles.contains(where: { $0.name.uppercased() == "MEMBER \(n)" }) { n += 1 }
        roles.append(RoleDraft(name: "MEMBER \(n)", summary: ""))
    }

    /// The last role stays. Removing the leader passes the lead to the first remaining role.
    mutating func removeRole(_ id: UUID) {
        guard roles.count > 1, let i = roles.firstIndex(where: { $0.id == id }) else { return }
        let wasLeader = roles[i].leads
        roles.remove(at: i)
        if wasLeader { roles[0].leads = true }
    }

    /// Exactly one role leads.
    mutating func makeLeader(_ id: UUID) {
        guard roles.contains(where: { $0.id == id }) else { return }
        for i in roles.indices { roles[i].leads = roles[i].id == id }
    }

    /// What still stops START QUEST, for the form to say. Empty when it can start. The same
    /// limits as the backend's (`QuestLimits`).
    var problems: [String] {
        var out: [String] = []
        if project == nil { out.append("Pick a project.") }
        let goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        if goal.isEmpty { out.append("Write the goal.") }
        if goal.count > QuestLimits.goal.upperBound { out.append("The goal is too long: at most \(QuestLimits.goal.upperBound) characters.") }
        if roles.isEmpty { out.append("Add a role.") }
        if roles.count > QuestLimits.roles.upperBound { out.append("At most \(QuestLimits.roles.upperBound) roles.") }
        let names = roles.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
        if names.contains(where: \.isEmpty) { out.append("Every role needs a name.") }
        if names.contains(where: { $0.count > QuestLimits.name.upperBound }) {
            out.append("Role names are at most \(QuestLimits.name.upperBound) characters.")
        }
        if names.contains(where: { !QuestLimits.validName($0) }) {
            out.append("Role names use letters, digits, spaces, - and _ only.")
        }
        if Set(names.filter { !$0.isEmpty }).count < names.filter({ !$0.isEmpty }).count { out.append("Role names must differ.") }
        let summaries = roles.map { $0.summary.trimmingCharacters(in: .whitespacesAndNewlines) }
        if summaries.contains(where: \.isEmpty) { out.append("Every role needs a summary.") }
        if summaries.contains(where: { $0.count > QuestLimits.summary.upperBound }) {
            out.append("Summaries are at most \(QuestLimits.summary.upperBound) characters.")
        }
        if roles.filter(\.leads).count != 1 { out.append("One role leads.") }
        return out
    }

    var canStart: Bool { problems.isEmpty }

    var request: NewQuestRequest? {
        guard canStart, let project else { return nil }
        return NewQuestRequest(
            project: project,
            goal: goal.trimmingCharacters(in: .whitespacesAndNewlines),
            roles: roles.map {
                .init(name: $0.name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
                      summary: $0.summary.trimmingCharacters(in: .whitespacesAndNewlines),
                      leads: $0.leads)
            })
    }
}
