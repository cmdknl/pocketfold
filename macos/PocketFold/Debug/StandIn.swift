#if DEBUG
import Foundation

/// A pretend pocketfold for the tests and the Debug screens: it answers with canned JSON and
/// starts nothing. Each command has a list of answers; the last one repeats.
actor StandIn: ProgramRunner {
    struct Answer: Sendable {
        var exitCode: Int32 = 0
        var json: String
        /// Never answers, for a screen that shows work going on.
        var hangs = false

        static func ok(_ json: String) -> Self { Self(json: json) }
        static func no(_ code: String, _ message: String) -> Self {
            Self(exitCode: 1, json: #"{"message": "\#(message)", "error": "\#(code)"}"#)
        }
        static let usage = Self(exitCode: 2, json: #"{"error": "usage", "message": "missing command."}"#)
        static let hanging = Self(json: "", hangs: true)
    }

    private var answers: [String: [Answer]]
    private(set) var calls: [PocketCommand] = []

    /// Keys are the command's words without `--json`, e.g. `serve --replace`. `service install`
    /// answers with any `--at-login` too.
    init(_ answers: [String: [Answer]]) { self.answers = answers }

    static func key(_ command: PocketCommand) -> String {
        command.arguments.filter { $0 != "--json" && $0 != "--stdin" }.joined(separator: " ")
    }

    func run(_ command: PocketCommand) async throws -> ProgramOutput {
        calls.append(command)
        var key = Self.key(command)
        if answers[key] == nil, case .serviceInstall = command { key = "service install" }
        guard var list = answers[key], let answer = list.first else { throw CocoaError(.fileNoSuchFile) }
        if list.count > 1 {
            list.removeFirst()
            answers[key] = list
        }
        if answer.hangs { try await Task.sleep(for: .seconds(3600)) }
        return ProgramOutput(exitCode: answer.exitCode, stdout: Data(answer.json.utf8))
    }

    func called() -> [String] { calls.map(Self.key) }
}

/// Answers in the shapes of docs/cli-json.md, with made-up names.
enum Canned {
    static let program = URL(filePath: "/Applications/Pocket Fold.app/Contents/MacOS/pocketfold")
    static let approveURL = "https://login.tailscale.com/f/serve?node=nExample"

    static let herdrOK = #"{"state": "ok", "message": "herdr is running.", "notes": [], "running": true}"#
    static let herdrOff = #"{"state": "needs_you", "message": "herdr isn't running.", "notes": [], "running": false}"#
    static let herdrMissing = #"{"state": "missing", "message": "herdr wasn't found.", "notes": [], "running": false, "cli": null}"#
    static let claudeOK = #"{"state": "ok", "message": "Claude Code's folder: /Users/you/.claude", "notes": [], "dir": "/Users/you/.claude", "from_env": false}"#
    static let claudeMissing = #"{"state": "needs_you", "message": "No sessions yet.", "notes": [], "dir": "/Users/you/.claude", "from_env": false}"#

    static let httpsSentence = "HTTPS certificates are off. Turn them on under DNS in the Tailscale admin console; the app connects over HTTPS only."
    static let taggedSentence = "This computer is tagged. `tailscale serve` sends no login for tagged computers, so the backend would refuse every request."

    /// Connected, with these problems (code and sentence), if any.
    static func tailscale(
        _ problems: [(code: String, sentence: String)] = [], login: String? = "you@example.com",
        serveAllowed: Bool = true
    ) -> String {
        let codes = problems.map { "\"\($0.code)\"" }
        let notes = problems.dropFirst().map { "\"\($0.sentence)\"" }
        return """
            {"state": "\(problems.isEmpty ? "ok" : "needs_you")",
             "message": "\(problems.first?.sentence ?? "Tailscale is connected as macbook.tail1234.ts.net.")",
             "notes": [\(notes.joined(separator: ", "))], "problem": \(codes.first ?? "null"),
             "problems": [\(codes.joined(separator: ", "))], "installed": true,
             "cli": "/Applications/Tailscale.app/Contents/MacOS/Tailscale", "backend_state": "Running",
             "running": true, "signed_in": true, "login": \(login.map { "\"\($0)\"" } ?? "null"),
             "host": "macbook.tail1234.ts.net", "serve_allowed": \(serveAllowed)}
            """
    }
    static let httpsOff = (code: "https_off", sentence: httpsSentence)
    static let tagged = (code: "tagged", sentence: taggedSentence)

    /// Not connected, for this reason; then it comes alone.
    static func tailscaleDown(_ code: String, _ sentence: String) -> String {
        """
        {"state": "\(code == "not_installed" ? "missing" : "needs_you")", "message": "\(sentence)", "notes": [],
         "problem": "\(code)", "problems": ["\(code)"], "installed": \(code != "not_installed"), "cli": null,
         "running": false, "signed_in": false, "login": null, "tailnet": null, "host": null, "tagged": null,
         "https": null, "serve_allowed": null}
        """
    }
    static let tailscaleOff = tailscaleDown("signed_out", "Tailscale is signed out.")
    static let tailscaleMissing = tailscaleDown("not_installed", "Tailscale isn't installed.")
    static let approvalSentence = "This computer waits for an admin to approve it in the Tailscale admin console."

    static let noConfig = #"{"exists": false, "readable": false, "error": null, "listen": null, "allowed_logins": [], "name": null, "projects": []}"#
    static let twoAccounts = #"{"exists": true, "readable": true, "allowed_logins": ["you@example.com", "someone.else@example.com"], "name": "macbook", "projects": []}"#
    static let noService = #"{"state": "missing", "installed": false, "running": false, "service_exe": null, "exe": null, "log": "/Users/you/Library/Logs/pocketfold.log"}"#
    static let earlierService = #"{"state": "ok", "installed": true, "running": true, "service_exe": "/Users/you/.local/bin/pocketfold", "exe": "/Users/you/.local/bin/pocketfold"}"#

    static func check(
        herdr: String = herdrOK, claude: String = claudeOK, tailscale: String = tailscale(),
        service: String = noService, config: String = noConfig, moreFolders: Int = 0, now: Date = .now
    ) -> String {
        func folder(_ name: String, hours: Double, ago: String, inConfig: Bool = false) -> String {
            let time = now.addingTimeInterval(-hours * 3600).formatted(.iso8601)
            return #"{"path": "/Users/you/code/\#(name)", "display": "~/code/\#(name)", "last_used": "\#(time)", "ago": "\#(ago)", "in_config": \#(inConfig)}"#
        }
        let folders = [
            folder("my-app", hours: 2.1, ago: "2 hours ago"), folder("website", hours: 30, ago: "yesterday"),
            folder("notes", hours: 100, ago: "4 days ago"),
        ] + (0..<moreFolders).map { folder("project-\($0 + 4)", hours: 130 + 24 * Double($0), ago: "a while ago") }
        return """
            {"version": "0.2.1", "herdr": \(herdr), "claude": \(claude), "tailscale": \(tailscale),
             "serve": {"state": "missing", "target": null, "ours": false}, "service": \(service),
             "config": \(config), "folders": [\(folders.joined(separator: ", "))], "suggested_name": "macbook"}
            """
    }

    static let configured = #"{"written": true, "backup": null, "restarted": false, "message": "Written."}"#
    static let serveOn = #"{"state": "on", "host": "macbook.tail1234.ts.net", "changed": true, "message": "It forwards to the backend."}"#
    static let serveApproval = #"{"state": "needs_approval", "host": "macbook.tail1234.ts.net", "approve_url": "\#(approveURL)", "message": "Open the link and approve it."}"#
    static let takenSentence = "https://macbook.tail1234.ts.net forwards to http://127.0.0.1:3000 now. Changing it stops that from working."
    static let serveTaken = #"{"state": "taken", "host": "macbook.tail1234.ts.net", "current": "http://127.0.0.1:3000", "message": "\#(takenSentence)"}"#
    static let installed = #"{"installed": true, "changed": true, "running": true, "warnings": [], "message": "The service is installed."}"#
    static func atLogin(_ on: Bool) -> String {
        #"{"starts_at_login": \#(on), "changed": true, "running": true, "message": "Set."}"#
    }
    static let portBusy = StandIn.Answer.no(
        "port_busy",
        "Something already listens on 127.0.0.1:8742, probably a backend you started. Stop it first, then try again. To see what it is: lsof -nP -iTCP:8742")

    static let statusOK = #"{"name": "macbook", "state": "ok", "running": true, "service_installed": true, "starts_at_login": true, "problem": null, "sessions": 3, "host": "macbook.tail1234.ts.net", "serve": "ours", "message": "Running, starts when you log in."}"#
    static let statusStopped = #"{"name": "macbook", "state": "stopped", "running": false, "service_installed": true, "starts_at_login": true, "problem": "stopped", "sessions": null, "running_version": null, "message": "Stopped."}"#
    static func statusProblem(_ problem: String, _ message: String) -> String {
        #"{"state": "needs_you", "running": false, "service_installed": true, "starts_at_login": true, "problem": "\#(problem)", "sessions": null, "message": "\#(message)"}"#
    }
    static let herdrOffStatus = statusProblem(
        "herdr_not_running", "herdr isn't running, and the backend needs it. Start herdr.")

    static let pair = #"{"link": "pocketfold://add?host=macbook.tail1234.ts.net&name=macbook", "host": "macbook.tail1234.ts.net", "name": "macbook", "warnings": []}"#
    static let pairWarnings = #"{"link": "pocketfold://add?host=macbook.tail1234.ts.net&name=macbook", "host": "macbook.tail1234.ts.net", "name": "macbook", "warnings": [{"code": "serve_not_ours", "message": "https://macbook.tail1234.ts.net doesn't forward to the backend, so the phone can't reach it yet."}]}"#

    /// A Mac where everything works.
    static let allWell: [String: [StandIn.Answer]] = [
        "check": [.ok(check())], "configure": [.ok(configured)], "serve": [.ok(serveOn)],
        "serve --replace": [.ok(serveOn)], "service install": [.ok(installed)], "status": [.ok(statusOK)],
        "start": [.ok(statusOK)], "stop": [.ok(statusStopped)], "restart": [.ok(statusOK)], "pair": [.ok(pair)],
        "service at-login on": [.ok(atLogin(true))], "service at-login off": [.ok(atLogin(false))],
    ]
}
#endif
