import Foundation

/// Where the backend lives. Only this host is ever contacted.
struct ServerConfig: Equatable, Sendable {
    let host: String

    init?(host raw: String) {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for scheme in ["https://", "http://", "wss://", "ws://"] where host.hasPrefix(scheme) {
            host.removeFirst(scheme.count)
        }
        while host.hasSuffix("/") { host.removeLast() }
        guard !host.isEmpty, !host.contains("/"), !host.contains(" "),
            URL(string: "https://\(host)")?.host != nil
        else { return nil }
        self.host = host
    }

    /// The local demo backend (`--demo`), reachable from the simulator only.
    var isLocal: Bool {
        host.hasPrefix("127.0.0.1") || host.hasPrefix("localhost")
    }

    /// Short name for the header, e.g. `linuxbox`.
    var shortName: String {
        isLocal ? "demo" : Self.name(of: host)
    }

    /// `linuxbox` for `linuxbox.tail1234.ts.net`; an IPv4 address, with or without its port, stays
    /// whole (`100.64.0.7`, not `100`).
    static func name(of host: String) -> String {
        isIPv4(host) ? host : String(host.split(separator: ".").first ?? Substring(host))
    }

    /// Four numbers 0–255 with dots, optionally `:port`.
    static func isIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return false }
        if parts.count == 2, parts[1].isEmpty || !parts[1].allSatisfy(\.isASCII) || Int(parts[1]) == nil {
            return false
        }
        let octets = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets.allSatisfy { o in
            !o.isEmpty && o.count <= 3 && o.allSatisfy { $0.isASCII && $0.isNumber } && Int(o)! <= 255
        }
    }

    var baseURL: URL { URL(string: "\(isLocal ? "http" : "https")://\(host)")! }
    var streamURL: URL { URL(string: "\(isLocal ? "ws" : "wss")://\(host)/v0/stream")! }
}

enum PocketError: Error, Equatable, Sendable {
    /// No HTTP answer: DNS failure, timeout, refused, TLS. Carries what URLSession reported, so
    /// `ConnectTrouble.diagnose` can tell the cases apart; nil when nothing more is known (the
    /// stream dropped). Usually Tailscale is off or the backend isn't running.
    case unreachable(URLError.Code?)
    case forbidden
    case server(status: Int, code: String)
    case badResponse
    /// An id for another computer, or one without its host, handed to this computer's client.
    /// A bug in the app; refused so an answer can't reach the wrong computer.
    case wrongHost

    var code: String? {
        if case .server(_, let code) = self { return code }
        return nil
    }

    static func from(_ error: Error) -> PocketError {
        if let e = error as? PocketError { return e }
        if let e = error as? URLError { return .unreachable(e.code) }
        return .badResponse
    }
}

/// HTTP client for API v0. Uses an ephemeral session: no disk cache, no cookies.
final class APIClient: Sendable {
    let config: ServerConfig
    let session: URLSession

    init(config: ServerConfig) {
        self.config = config
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 15
        c.waitsForConnectivity = false
        // The demo's computer is answered inside the app (API/Demo.swift): nothing goes out.
        if config.isDemo { c.protocolClasses = [DemoURLProtocol.self] }
        session = URLSession(configuration: c)
    }

    func agents() async throws -> [Agent] {
        try await get(AgentList.self, ["agents"]).agents
    }

    /// The computer's name and the backend's version. 404 from a backend before 0.1.3.
    func info() async throws -> Info {
        try await get(Info.self, ["info"])
    }

    // MARK: - Ids with their host (API/HostIDs.swift)

    /// The backend's own id for an id of this computer: `mybox/term_abc` → `term_abc`.
    /// Anything else throws, so a call can't go to the wrong computer.
    func local(_ id: String) throws -> String {
        guard let (host, local) = HostID.split(id), host == config.host, !local.isEmpty else {
            throw PocketError.wrongHost
        }
        return local
    }

    /// The only way responses and stream events are decoded: the result's ids carry this host.
    func decode<T: Decodable & HostScoped>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try Wire.decoder().decode(T.self, from: data).scoped(to: config.host)
        } catch {
            throw PocketError.badResponse
        }
    }

    /// Counts and times for the overview. 503 `stats_not_ready` for a moment after the backend
    /// starts; 404 from a backend that predates it.
    func stats() async throws -> Stats {
        try await get(Stats.self, ["stats"])
    }

    func messages(_ agent: String, before: String? = nil, limit: Int = 60) async throws -> MessagePage {
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if let before { query.append(URLQueryItem(name: "before", value: before)) }
        return try await get(MessagePage.self, ["agents", try local(agent), "messages"], query: query)
    }

    func fullOutput(_ agent: String, message: String) async throws -> FullToolOutput {
        try await get(FullToolOutput.self, ["agents", try local(agent), "messages", message, "full"])
    }

    func pending(_ agent: String) async throws -> Pending {
        try await get(Pending.self, ["agents", try local(agent), "pending"])
    }

    func projects() async throws -> [Project] {
        try await get(ProjectList.self, ["projects"]).projects
    }

    /// Starts Claude in a project folder. The backend waits until Claude is ready, which can take
    /// up to about half a minute, so this request gets a longer timeout.
    func startAgent(project: String, prompt: String?, images: [String] = []) async throws -> StartedAgent {
        let body = StartAgentRequest(project: project, prompt: prompt, images: images.isEmpty ? nil : images)
        let data = try await send("POST", ["agents"], body: body, timeout: 60)
        return try decode(StartedAgent.self, from: data)
    }

    /// Closes the session's pane in herdr; the transcript stays on the PC. Already gone counts as closed.
    func close(_ agent: String) async throws {
        let id = try local(agent)
        do {
            _ = try await send("DELETE", ["agents", id], body: Optional<PromptRequest>.none)
        } catch PocketError.server(404, "agent_not_found") {
            return
        }
    }

    func prompt(_ agent: String, text: String, images: [String] = [], direct: Bool = false) async throws {
        let body = PromptRequest(text: text, images: images.isEmpty ? nil : images, direct: direct ? true : nil)
        _ = try await send("POST", ["agents", try local(agent), "prompt"], body: body)
    }

    /// Stores an image on the PC for the next prompt and returns its id. The phone never sees
    /// where it is stored.
    func uploadImage(
        _ data: Data, contentType: String, progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> String {
        let response = try await sendRaw(
            "POST", ["images"], body: data, contentType: contentType, timeout: 120, progress: progress)
        return try decode(UploadedImage.self, from: response).id
    }

    func respond(_ agent: String, _ request: RespondRequest) async throws {
        _ = try await send("POST", ["agents", try local(agent), "respond"], body: request)
    }

    /// Request for the WebSocket stream, with the same headers as REST calls.
    func streamRequest() -> URLRequest {
        var r = URLRequest(url: config.streamURL)
        addHeaders(&r)
        return r
    }

    // MARK: - Plumbing

    /// For API extensions kept in their own files (Quests.swift).
    func getJSON<T: Decodable & HostScoped>(_ type: T.Type, _ path: [String]) async throws -> T {
        try await get(type, path)
    }

    func sendJSON<B: Encodable>(_ method: String, _ path: [String], body: B?, timeout: TimeInterval? = nil) async throws -> Data {
        try await send(method, path, body: body, timeout: timeout)
    }

    private func get<T: Decodable & HostScoped>(
        _ type: T.Type, _ path: [String], query: [URLQueryItem] = []
    ) async throws -> T {
        let data = try await send("GET", path, query: query, body: Optional<PromptRequest>.none)
        return try decode(T.self, from: data)
    }

    private func send<B: Encodable>(
        _ method: String, _ path: [String], query: [URLQueryItem] = [], body: B?, timeout: TimeInterval? = nil
    ) async throws -> Data {
        let data = try body.map { try JSONEncoder().encode($0) }
        return try await sendRaw(method, path, query: query, body: data, contentType: "application/json", timeout: timeout)
    }

    private func sendRaw(
        _ method: String, _ path: [String], query: [URLQueryItem] = [], body: Data?, contentType: String,
        timeout: TimeInterval? = nil, progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Data {
        var url = config.baseURL.appending(component: "v0")
        for part in path { url = url.appending(component: part) }
        if !query.isEmpty { url = url.appending(queryItems: query) }

        var request = URLRequest(url: url)
        request.httpMethod = method
        if let timeout { request.timeoutInterval = timeout }
        addHeaders(&request)
        if body != nil {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }

        let data: Data
        let response: URLResponse
        do {
            if let body, let progress {
                (data, response) = try await session.upload(for: request, from: body, delegate: UploadProgress(progress))
            } else {
                request.httpBody = body
                (data, response) = try await session.data(for: request)
            }
        } catch {
            throw PocketError.from(error)
        }
        guard let http = response as? HTTPURLResponse else { throw PocketError.badResponse }
        switch http.statusCode {
        case 200..<300:
            return data
        case 403:
            throw PocketError.forbidden
        default:
            let code = (try? JSONDecoder().decode(APIErrorBody.self, from: data))?.code ?? "http_\(http.statusCode)"
            throw PocketError.server(status: http.statusCode, code: code)
        }
    }

    private func addHeaders(_ request: inout URLRequest) {
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        #if DEBUG
        // The demo backend runs without `tailscale serve`, which normally sets this header.
        // Release builds never send it.
        if config.isLocal {
            request.setValue("dev", forHTTPHeaderField: "Tailscale-User-Login")
        }
        #endif
    }
}

/// Reports how much of an upload has been sent, from 0 to 1.
private final class UploadProgress: NSObject, URLSessionTaskDelegate, Sendable {
    let report: @Sendable (Double) -> Void

    init(_ report: @escaping @Sendable (Double) -> Void) {
        self.report = report
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64, totalBytesExpectedToSend: Int64
    ) {
        guard totalBytesExpectedToSend > 0 else { return }
        report(Double(totalBytesSent) / Double(totalBytesExpectedToSend))
    }
}
