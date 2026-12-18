import Foundation

// Ids that carry their computer (docs/multi-host.md, "IDs carry their computer"). Quest ids (`q7`)
// collide between computers for certain and session ids now and then, so inside the app every agent
// and quest id is `<host>/<id>`: `linuxbox.tail1234.ts.net/term_abc`. The host's `APIClient` adds
// the host when it decodes (`scoped(to:)`) and strips it when it calls the API (`APIClient.local`).
// Everything above the client (routes, pendings, waitingSince, the pure logic) works on these
// strings as before.
//
// The separator is `/`: `ServerConfig` refuses a host with a `/` in it, so splitting at the first
// `/` always gives the host back, whatever the backend's own id holds.
//
// Prefixed: agent ids wherever they appear (Agent, StartedAgent, StartedQuest's leader, quest
// roles, SessionStats, stream events) and quest ids (Quest, Agent's `quest`). Not prefixed: ids
// that only ever go back to the same session on the same computer (message ids and the
// `next_before` cursor, tool call ids, image ids, Claude's own session ids in stats).

enum HostID {
    static let separator: Character = "/"

    static func make(_ host: String, _ id: String) -> String {
        "\(host)\(separator)\(id)"
    }

    /// The host and the backend's own id, or nil for an id without a host.
    static func split(_ scoped: String) -> (host: String, id: String)? {
        guard let i = scoped.firstIndex(of: separator) else { return nil }
        let host = String(scoped[..<i])
        guard !host.isEmpty else { return nil }
        return (host, String(scoped[scoped.index(after: i)...]))
    }

    static func host(of scoped: String) -> String? { split(scoped)?.host }
}

/// Every type the client decodes says which of its ids carry the host. Types without agent or
/// quest ids return themselves; the conformance is still required, so a new response type can't
/// skip the question.
protocol HostScoped {
    func scoped(to host: String) -> Self
}

extension Agent: HostScoped {
    func scoped(to host: String) -> Agent {
        var a = self
        a.id = HostID.make(host, id)
        a.quest = quest?.scoped(to: host)
        return a
    }
}

extension AgentList: HostScoped {
    func scoped(to host: String) -> AgentList { AgentList(agents: agents.map { $0.scoped(to: host) }) }
}

extension AgentQuest: HostScoped {
    func scoped(to host: String) -> AgentQuest {
        var q = self
        q.id = HostID.make(host, id)
        return q
    }
}

extension StartedAgent: HostScoped {
    func scoped(to host: String) -> StartedAgent { StartedAgent(agent: agent.scoped(to: host), promptSent: promptSent) }
}

extension StreamEvent: HostScoped {
    func scoped(to host: String) -> StreamEvent {
        switch self {
        case .statusChanged(let id, let status): .statusChanged(id: HostID.make(host, id), status: status)
        case .messagesAppended(let id): .messagesAppended(id: HostID.make(host, id))
        case .agentsChanged, .questsChanged, .unknown: self
        }
    }
}

extension Quest: HostScoped {
    func scoped(to host: String) -> Quest {
        var q = self
        q.id = HostID.make(host, id)
        q.roles = roles?.map { $0.scoped(to: host) }
        return q
    }
}

extension QuestRole: HostScoped {
    func scoped(to host: String) -> QuestRole {
        var r = self
        r.agent = agent.map { HostID.make(host, $0) }
        return r
    }
}

extension QuestList: HostScoped {
    func scoped(to host: String) -> QuestList { QuestList(quests: quests.map { $0.scoped(to: host) }) }
}

extension StartedQuest: HostScoped {
    func scoped(to host: String) -> StartedQuest {
        StartedQuest(quest: quest.scoped(to: host), leader: leader?.scoped(to: host))
    }
}

extension Stats: HostScoped {
    func scoped(to host: String) -> Stats {
        var s = self
        s.sessions = sessions.map { $0.scoped(to: host) }
        return s
    }
}

extension SessionStats: HostScoped {
    func scoped(to host: String) -> SessionStats {
        var s = self
        s.agent = agent.map { HostID.make(host, $0) }
        return s
    }
}

// No agent or quest ids in these.
extension MessagePage: HostScoped { func scoped(to host: String) -> MessagePage { self } }
extension FullToolOutput: HostScoped { func scoped(to host: String) -> FullToolOutput { self } }
extension Pending: HostScoped { func scoped(to host: String) -> Pending { self } }
extension ProjectList: HostScoped { func scoped(to host: String) -> ProjectList { self } }
extension UploadedImage: HostScoped { func scoped(to host: String) -> UploadedImage { self } }
extension Info: HostScoped { func scoped(to host: String) -> Info { self } }
