import Foundation

// The built-in demo (docs/design.md section 19): a made-up computer answered inside the app, for
// App Review and for anyone without a computer at hand. Its data is the backend's own `--demo`
// answers, captured once and bundled (Resources/Demo). Nothing leaves the phone: every request of
// the demo's client is answered here, and its live stream is never opened. Nothing is stored:
// the state lives in memory and starts fresh with every demo.

extension ServerConfig {
    /// The demo's made-up computer. `.invalid` never resolves, so even a request that slipped past
    /// the demo's client could not reach anything.
    static let demo = ServerConfig(host: "demo.invalid")!

    var isDemo: Bool { host == Self.demo.host }
}

/// What the demo backend would have sent on the stream, with the backend's own ids.
enum DemoEvent: Equatable, Sendable {
    case statusChanged(id: String, status: AgentStatus)
    case messagesAppended(id: String)
    case agentsChanged
    case questsChanged
}

/// The backend's `--demo` (crates/server/src/demo.rs), in memory: a worker with a chat, an asker
/// waiting on a Bash prompt, and a quest in its brief stage. Answers the same routes with the same
/// codes. One per app, reset whenever a demo starts.
final class DemoBackend: @unchecked Sendable {
    static let shared = DemoBackend()

    static let worker = "demo-worker"
    static let asker = "demo-asker"
    static let quest = "q1"
    static let project = "garden-notes"
    /// What the demo answers to a message, since no Claude runs behind it.
    static let reply = "In the demo Claude doesn't answer. On your own computer it would carry on here."
    /// Upload refused with this code; the app shows "Photos aren't sent in the demo."
    static let noPhotosCode = "demo_no_photos"

    private let lock = NSLock()
    private var askerBlocked = true
    private var questUnderway = false
    private var workerMessages: [[String: Any]] = []
    private var listeners: [UUID: AsyncStream<DemoEvent>.Continuation] = [:]

    private init() { reset() }

    /// A fresh demo: the backend's starting state. Ends any open event streams.
    func reset() {
        lock.withLock {
            askerBlocked = true
            questUnderway = false
            workerMessages = (Self.fixture("worker-messages")["messages"] as? [[String: Any]]) ?? []
            for listener in listeners.values { listener.finish() }
            listeners = [:]
        }
    }

    /// The events a stream would carry, for the demo computer's `HostModel`.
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
        case ("GET", 1, "projects", _, _): return ok(Self.fixture("projects"))
        case ("GET", 1, "stats", _, _): return ok(Self.fixture("stats"))
        case ("GET", 1, "quests", _, _): return ok(["quests": [quest()]])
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
            return (json["project"] as? String) == Self.project
                ? ok(["quest": quest(), "leader": agents()[0]], status: 201)
                : error(404, "project_not_found")
        case ("POST", 3, "quests", "brief-ok", _) where p[1] == Self.quest: return briefOK()
        case ("DELETE", 2, "quests", _, _) where p[1] == Self.quest: return Answer(status: 204, body: Data())
        default: return error(404, "not_found", "not found")
        }
    }

    private func known(_ id: String) -> Bool { id == Self.worker || id == Self.asker }

    private func agents() -> [[String: Any]] {
        let (blocked, underway) = lock.withLock { (askerBlocked, questUnderway) }
        let list = (Self.fixture("agents")["agents"] as? [[String: Any]]) ?? []
        return list.map { agent in
            var agent = agent
            if agent["id"] as? String == Self.asker { agent["status"] = blocked ? "blocked" : "working" }
            if var quest = agent["quest"] as? [String: Any] {
                quest["stage"] = underway ? "underway" : "brief"
                agent["quest"] = quest
            }
            return agent
        }
    }

    private func quest() -> [String: Any] {
        let underway = lock.withLock { questUnderway }
        return underway ? Self.fixture("quest-underway") : ((Self.fixture("quests")["quests"] as? [[String: Any]])?.first ?? [:])
    }

    private func messages(_ id: String) -> Answer {
        guard known(id) else { return error(404, "agent_not_found") }
        guard id == Self.worker else { return error(404, "no_transcript", "no transcript for this agent") }
        let all = lock.withLock { workerMessages }
        return ok(["messages": all, "next_before": NSNull()])
    }

    private func full(_ id: String, _ message: String) -> Answer {
        guard known(id) else { return error(404, "agent_not_found") }
        guard id == Self.worker, message == "m3" else { return error(404, "message_not_found") }
        return ok(Self.fixture("worker-m3-full"))
    }

    private func pending(_ id: String) -> Answer {
        guard known(id) else { return error(404, "agent_not_found") }
        guard id == Self.asker, lock.withLock({ askerBlocked }) else {
            return error(409, "not_pending", "agent is not waiting for a response")
        }
        return ok(Self.fixture("asker-pending"))
    }

    private func prompt(_ id: String, _ json: [String: Any]) -> Answer {
        guard known(id) else { return error(404, "agent_not_found") }
        if id == Self.asker {
            guard json["direct"] as? Bool == true else { return error(409, "member_needs_direct") }
            if lock.withLock({ askerBlocked }) { return error(409, "agent_blocked") }
            return Answer(status: 204, body: Data())
        }
        let text = json["text"] as? String ?? ""
        lock.withLock {
            let n = workerMessages.count
            workerMessages.append(["id": "m\(n + 1)", "timestamp": NSNull(),
                                   "body": ["kind": "user_text", "text": text]])
            workerMessages.append(["id": "m\(n + 2)", "timestamp": NSNull(),
                                   "body": ["kind": "assistant_text", "text": Self.reply]])
        }
        send(.messagesAppended(id: Self.worker))
        return Answer(status: 204, body: Data())
    }

    private func respond(_ id: String, _ json: [String: Any]) -> Answer {
        guard known(id) else { return error(404, "agent_not_found") }
        guard id == Self.asker, lock.withLock({ askerBlocked }) else {
            return error(409, "not_pending", "agent is not waiting for a response")
        }
        guard json["fingerprint"] as? String == "demo-prompt" else { return error(409, "prompt_changed") }
        lock.withLock { askerBlocked = false }
        send(.statusChanged(id: Self.asker, status: .working))
        return Answer(status: 204, body: Data())
    }

    /// Nothing starts in the demo: like the backend, it answers with the worker.
    private func start(_ json: [String: Any]) -> Answer {
        guard json["project"] as? String == Self.project else { return error(404, "project_not_found") }
        let text = json["prompt"] as? String
        if let text { _ = prompt(Self.worker, ["text": text]) }
        return ok(["agent": agents()[0], "prompt_sent": text != nil], status: 201)
    }

    private func briefOK() -> Answer {
        let was = lock.withLock { () -> Bool in
            defer { questUnderway = true }
            return questUnderway
        }
        if was { return error(409, "wrong_stage", "the brief was already agreed") }
        send(.questsChanged, .agentsChanged)
        return ok(quest())
    }

    // MARK: - Plumbing

    private func ok(_ object: Any, status: Int = 200) -> Answer {
        Answer(status: status, body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }

    private func error(_ status: Int, _ code: String, _ message: String? = nil) -> Answer {
        ok(["code": code, "message": message ?? code.replacingOccurrences(of: "_", with: " ")], status: status)
    }

    /// A captured answer from Resources/Demo, `demo-<name>.json`.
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
        let answer = DemoBackend.shared.answer(method: request.httpMethod ?? "GET", path: path, body: body())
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
