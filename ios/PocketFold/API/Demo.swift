import Foundation

// The built-in demo (docs/design.md section 19): two made-up computers answered inside the app,
// for App Review and for anyone without a computer at hand. Their data is written for the demo, in
// the backend's API shapes (Resources/Demo and `DemoHistory`). Nothing leaves the phone: every
// request of a demo client is answered here, and no live stream is opened. Nothing is stored: the
// state lives in memory and starts fresh with every demo.

extension ServerConfig {
    /// The demo's made-up computers, named like a real pair. Under `.invalid`, which never
    /// resolves, so even a request that slipped past a demo client could not reach anything.
    static let demoComputers = ["macbook", "linuxbox"].map { ServerConfig(host: "\($0).demo.invalid")! }
    static var demo: ServerConfig { demoComputers[0] }

    var isDemo: Bool { host.hasSuffix(".demo.invalid") }
}

/// What a demo backend would have sent on the stream, with the backend's own ids.
enum DemoEvent: Equatable, Sendable {
    case statusChanged(id: String, status: AgentStatus)
    case messagesAppended(id: String)
    case agentsChanged
    case questsChanged
}

/// One demo computer's backend, in memory. `macbook` has `garden-notes` (a session waiting on a
/// Bash prompt, one with a full chat, a quest underway) and three more projects; `linuxbox` has
/// two projects and a third shared with macbook. Answers the backend's routes with its codes and
/// statuses. Sessions, chats, prompts and quests are bundled JSON (Resources/Demo,
/// `demo-<computer>-…` and `demo-messages-<session>`); the history and "minutes ago" are made
/// relative to now when a demo starts. Reset whenever a demo starts.
final class DemoBackend: @unchecked Sendable {
    static let all = ["macbook", "linuxbox"].map(DemoBackend.init(computer:))

    /// The backend for a demo host, `macbook.demo.invalid` → macbook.
    static func backend(for host: String?) -> DemoBackend? {
        all.first { host == "\($0.computer).demo.invalid" }
    }

    static func resetAll() { for backend in all { backend.reset() } }

    static let waiting = "demo-reminders"
    static let ready = "demo-layout"
    static let quest = "q1"
    static let project = "garden-notes"
    static let fingerprint = "demo-push"
    /// What the demo answers to a message, since no Claude runs behind it.
    static let reply = "In the demo Claude doesn't answer. On your own computer it would carry on here."
    /// Upload refused with this code; the app shows "Photos aren't sent in the demo."
    static let noPhotosCode = "demo_no_photos"
    /// Minutes since each session last did something: from now to three weeks.
    static let ago: [String: Int] = [
        "demo-reminders": 1, "demo-layout": 12, "demo-upload": 40, "demo-lead": 6, "demo-builder": 0,
        "demo-tides": 125, "demo-coins": 300, "demo-quiet": 4320,
        "demo-arrivals": 0, "demo-export": 1440, "demo-offline": 8640, "demo-moon": 20160, "demo-postgres": 30240,
    ]

    let computer: String
    /// This computer's sessions, as bundled.
    let ids: [String]
    private let lock = NSLock()
    private var started = Date()
    private var answered = false
    private var questUnderway = true
    private var messages: [String: [[String: Any]]] = [:]
    private var listeners: [UUID: AsyncStream<DemoEvent>.Continuation] = [:]

    private init(computer: String) {
        self.computer = computer
        ids = ((Self.fixture("\(computer)-agents")["agents"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }
        reset()
    }

    /// A fresh demo, made relative to now. Ends any open event streams.
    func reset() {
        lock.withLock {
            started = Date()
            answered = false
            questUnderway = true
            messages = Dictionary(uniqueKeysWithValues: ids.map { id in
                (id, (Self.fixture("messages-\(id)")["messages"] as? [[String: Any]]) ?? [])
            })
            for listener in listeners.values { listener.finish() }
            listeners = [:]
        }
    }

    /// The events a stream would carry, for this demo computer's `HostModel`.
    func events() -> AsyncStream<DemoEvent> {
        AsyncStream { continuation in
            let id = UUID()
            lock.withLock { listeners[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                self?.lock.withLock { _ = self?.listeners.removeValue(forKey: id) }
            }
        }
    }

    private func send(_ events: DemoEvent...) {
        let listeners = lock.withLock { Array(self.listeners.values) }
        for listener in listeners { for event in events { listener.yield(event) } }
    }

    // MARK: - Routes

    struct Answer {
        var status: Int
        var body: Data
    }

    /// One request, as the backend would answer it. `path` is everything after `/v0/`.
    func answer(method: String, path: [String], body: Data?) -> Answer {
        let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        let p = path + Array(repeating: "", count: max(0, 5 - path.count))
        // (method, length, first, third, fifth part): `agents/<id>/messages/<m>/full` and the like.
        switch (method, path.count, p[0], p[2], p[4]) {
        case ("GET", 1, "info", _, _): return ok(Self.fixture("info"))
        case ("GET", 1, "agents", _, _): return ok(["agents": agents()])
        case ("GET", 1, "projects", _, _): return ok(Self.fixture("\(computer)-projects"))
        case ("GET", 1, "stats", _, _):
            return ok(DemoHistory.stats(computer: computer, now: Date(), started: lock.withLock { started }))
        case ("GET", 1, "quests", _, _): return ok(["quests": quests()])
        case ("GET", 3, "agents", "messages", _): return messages(p[1])
        case ("GET", 5, "agents", "messages", "full"): return full(p[1], p[3])
        case ("GET", 3, "agents", "pending", _): return pending(p[1])
        case ("POST", 3, "agents", "prompt", _): return prompt(p[1], json)
        case ("POST", 3, "agents", "respond", _): return respond(p[1], json)
        case ("POST", 1, "agents", _, _): return start(json)
        case ("DELETE", 2, "agents", _, _):
            return known(p[1]) ? Answer(status: 204, body: Data()) : error(404, "agent_not_found")
        case ("POST", 1, "images", _, _):
            return error(400, Self.noPhotosCode, "photos aren't sent in the demo")
        case ("POST", 1, "quests", _, _):
            guard let quest = quests().first, (json["project"] as? String) == quest["project"] as? String else {
                return error(404, "project_not_found")
            }
            let leader = agents().first { ($0["role"] as? [String: Any])?["leads"] as? Bool == true } ?? [:]
            return ok(["quest": quest, "leader": leader], status: 201)
        case ("POST", 3, "quests", "brief-ok", _) where p[1] == Self.quest && hasQuest: return briefOK()
        case ("DELETE", 2, "quests", _, _) where p[1] == Self.quest && hasQuest: return Answer(status: 204, body: Data())
        default: return error(404, "not_found", "not found")
        }
    }

    private func known(_ id: String) -> Bool { ids.contains(id) }
    private var hasQuest: Bool { !(quests().isEmpty) }

    private func agents() -> [[String: Any]] {
        let (answered, underway, now) = lock.withLock { (self.answered, questUnderway, Date()) }
        let list = (Self.fixture("\(computer)-agents")["agents"] as? [[String: Any]]) ?? []
        return list.map { agent in
            var agent = agent
            let id = agent["id"] as? String ?? ""
            if id == Self.waiting && answered { agent["status"] = "working" }
            agent["last_activity"] = DemoHistory.stamp(now.addingTimeInterval(-Double(Self.ago[id] ?? 0) * 60))
            if var quest = agent["quest"] as? [String: Any] {
                quest["stage"] = underway ? "underway" : "brief"
                agent["quest"] = quest
            }
            return agent
        }
    }

    private func quests() -> [[String: Any]] {
        let (underway, started) = lock.withLock { (questUnderway, self.started) }
        let list = (Self.fixture("\(computer)-quests")["quests"] as? [[String: Any]]) ?? []
        return list.map { quest in
            var quest = quest
            quest["stage"] = underway ? "underway" : "brief"
            quest["created_at"] = DemoHistory.stamp(started.addingTimeInterval(-95 * 60))
            quest["brief_agreed_at"] = underway ? DemoHistory.stamp(started.addingTimeInterval(-80 * 60)) : NSNull()
            return quest
        }
    }

    private func messages(_ id: String) -> Answer {
        guard known(id) else { return error(404, "agent_not_found") }
        let all = lock.withLock { messages[id] ?? [] }
        return ok(["messages": all, "next_before": NSNull()])
    }

    private func full(_ id: String, _ message: String) -> Answer {
        guard known(id) else { return error(404, "agent_not_found") }
        let output = Self.fixture("full-\(id)-\(message)")
        return output.isEmpty ? error(404, "message_not_found") : ok(output)
    }

    private func pending(_ id: String) -> Answer {
        guard known(id) else { return error(404, "agent_not_found") }
        guard id == Self.waiting, !lock.withLock({ answered }) else {
            return error(409, "not_pending", "agent is not waiting for a response")
        }
        return ok(Self.fixture("pending-\(id)"))
    }

    /// A quest member that doesn't lead takes a message only "directly", as on a real computer.
    private func isMember(_ id: String) -> Bool {
        let agent = agents().first { $0["id"] as? String == id }
        return (agent?["role"] as? [String: Any])?["leads"] as? Bool == false
    }

    private func prompt(_ id: String, _ json: [String: Any]) -> Answer {
        guard known(id) else { return error(404, "agent_not_found") }
        if isMember(id), json["direct"] as? Bool != true { return error(409, "member_needs_direct") }
        if id == Self.waiting, !lock.withLock({ answered }) { return error(409, "agent_blocked") }
        let text = json["text"] as? String ?? ""
        lock.withLock {
            var list = messages[id] ?? []
            list.append(Self.message(list.count + 1, ["kind": "user_text", "text": text]))
            list.append(Self.message(list.count + 1, ["kind": "assistant_text", "text": Self.reply]))
            messages[id] = list
        }
        send(.messagesAppended(id: id))
        return Answer(status: 204, body: Data())
    }

    /// The push goes through: the session works on, and its chat shows the push.
    private func respond(_ id: String, _ json: [String: Any]) -> Answer {
        guard known(id) else { return error(404, "agent_not_found") }
        guard id == Self.waiting, !lock.withLock({ answered }) else {
            return error(409, "not_pending", "agent is not waiting for a response")
        }
        guard json["fingerprint"] as? String == Self.fingerprint else { return error(409, "prompt_changed") }
        lock.withLock {
            answered = true
            var list = messages[id] ?? []
            list.append(Self.message(list.count + 1, ["kind": "tool_result", "tool": "Bash", "call_id": "c3",
                "preview": "To origin: watering-reminders -> watering-reminders", "truncated": false, "is_error": false]))
            list.append(Self.message(list.count + 1, ["kind": "assistant_text",
                "text": "Pushed. The branch is ready for a pull request."]))
            messages[id] = list
        }
        send(.statusChanged(id: id, status: .working), .messagesAppended(id: id))
        return Answer(status: 204, body: Data())
    }

    /// Nothing starts in the demo: like the backend's, it answers with a session that is there,
    /// the newest in that project on this computer.
    private func start(_ json: [String: Any]) -> Answer {
        let project = json["project"] as? String
        let projects = ((Self.fixture("\(computer)-projects")["projects"] as? [[String: Any]]) ?? []).compactMap { $0["key"] as? String }
        guard let project, projects.contains(project) else { return error(404, "project_not_found") }
        let agent = agents()
            .filter { $0["project"] as? String == project && $0["role"] is NSNull }
            .min { (Self.ago[$0["id"] as? String ?? ""] ?? 0) < (Self.ago[$1["id"] as? String ?? ""] ?? 0) } ?? [:]
        let text = json["prompt"] as? String
        if let text, let id = agent["id"] as? String, id != Self.waiting { _ = prompt(id, ["text": text]) }
        return ok(["agent": agent, "prompt_sent": text != nil], status: 201)
    }

    private func briefOK() -> Answer {
        let was = lock.withLock { () -> Bool in
            defer { questUnderway = true }
            return questUnderway
        }
        if was { return error(409, "wrong_stage", "the brief was already agreed") }
        send(.questsChanged, .agentsChanged)
        return ok(quests().first ?? [:])
    }

    // MARK: - Plumbing

    private static func message(_ n: Int, _ body: [String: Any]) -> [String: Any] {
        ["id": "m\(n)", "timestamp": NSNull(), "body": body]
    }

    private func ok(_ object: Any, status: Int = 200) -> Answer {
        Answer(status: status, body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }

    private func error(_ status: Int, _ code: String, _ message: String? = nil) -> Answer {
        ok(["code": code, "message": message ?? code.replacingOccurrences(of: "_", with: " ")], status: status)
    }

    /// A bundled answer from Resources/Demo, `demo-<name>.json`; empty when there is none.
    static func fixture(_ name: String) -> [String: Any] {
        guard let url = Bundle.main.url(forResource: "demo-\(name)", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return object
    }
}

/// Answers every request of the demo's `URLSession` from `DemoBackend`. It is that session's only
/// way out: whatever the request, nothing goes to the network.
final class DemoURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url
        var path = url?.pathComponents.filter { $0 != "/" } ?? []
        if path.first == "v0" { path.removeFirst() }
        // A host that isn't one of the demo computers gets the backend's 404, never the network.
        let answer = DemoBackend.backend(for: url?.host)?.answer(method: request.httpMethod ?? "GET", path: path, body: body())
            ?? DemoBackend.Answer(status: 404, body: Data(#"{"code":"not_found","message":"not found"}"#.utf8))
        let response = HTTPURLResponse(url: url ?? ServerConfig.demo.baseURL, statusCode: answer.status,
                                       httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    /// The request body: `httpBody`, or read from the stream URLSession hands a protocol instead.
    private func body() -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}
