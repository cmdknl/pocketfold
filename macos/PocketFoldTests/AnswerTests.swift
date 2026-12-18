import Foundation
import Testing

@testable import PocketFold

/// What `docs/cli-json.md` says, as the app reads it.
struct AnswerTests {
    private func read<A: Decodable>(_ json: String, exit: Int32 = 0) throws -> A {
        try Backend.read(ProgramOutput(exitCode: exit, stdout: Data(json.utf8)))
    }

    @Test func checkInFull() throws {
        // A real answer of 0.2.1 on macOS (keys in alphabetical order), with the names changed.
        let check: CheckAnswer = try read(Self.realCheck)
        #expect(check.herdr?.state == .ok)
        #expect(check.herdr?.claudeIntegration == false)
        #expect(check.tailscale?.login == "you@example.com")
        #expect(check.tailscale?.serveAllowed == true)
        #expect(check.service?.serviceExe == "/Users/you/.local/bin/pocketfold")
        #expect(check.service?.log == "/Users/you/Library/Logs/pocketfold.log")
        #expect(check.config?.allowedLogins == ["you@example.com"])
        #expect(check.config?.projects == [.init(key: "app", path: "/Users/you/app")])
        #expect(check.folders?.first?.inConfig == true)
        #expect(check.suggestedName == "macbook")
    }

    @Test func missingAndNullFieldsAreFine() throws {
        let empty: CheckAnswer = try read("{}")
        #expect(empty.tailscale == nil)
        let check: CheckAnswer = try read(#"{"tailscale": {"state": "missing", "login": null}, "folders": null, "new_field": 1}"#)
        #expect(check.tailscale?.state == .missing)
        #expect(check.tailscale?.login == nil)
        let odd: CheckAnswer = try read(#"{"herdr": {"state": "a_new_state"}}"#)
        #expect(odd.herdr?.state == .other("a_new_state"))
    }

    @Test func serveAnswers() throws {
        let approval: ServeAnswer = try read(Canned.serveApproval)
        #expect(approval.state == "needs_approval")
        #expect(approval.approveUrl == Canned.approveURL)
        let taken: ServeAnswer = try read(Canned.serveTaken)
        #expect(taken.state == "taken")
        #expect(taken.current == "http://127.0.0.1:3000")
    }

    @Test func statusWithAndWithoutResult() throws {
        let status: StatusAnswer = try read(Canned.statusStopped)
        #expect(status.running == false)
        #expect(status.sessions == nil)
        #expect(status.ok == nil)
        let stop: StatusAnswer = try read(#"{"ok": false, "result": "Stop it where it runs.", "state": "ok", "started_by": "hand"}"#)
        #expect(stop.ok == false)
        #expect(stop.startedBy == "hand")
    }

    @Test func errorsAndUsage() {
        #expect(throws: BackendError.failed(code: "bad_name", message: "Too long.")) {
            let _: ConfigureAnswer = try read(#"{"message": "Too long.", "error": "bad_name"}"#, exit: 1)
        }
        // An older backend prints its usage in words; only the exit code counts.
        #expect(throws: BackendError.tooOld) { let _: CheckAnswer = try read("usage: …", exit: 2) }
        #expect(throws: BackendError.unreadable) { let _: CheckAnswer = try read("not json") }
        #expect(throws: BackendError.unreadable) { let _: CheckAnswer = try read("", exit: 1) }
    }

    @Test func settingsWriteNullForNoName() throws {
        func json(_ s: ConfigureSettings) throws -> NSDictionary {
            try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? NSDictionary)
        }
        let none = try json(.init(allowedLogins: ["a@b.c"], name: nil, projects: [.init(key: nil, path: "/x")]))
        #expect(none == ["allowed_logins": ["a@b.c"], "name": NSNull(), "projects": [["path": "/x"]]])
        let all = try json(
            .init(allowedLogins: [], name: "box", projects: [.init(key: "k", path: "/x")], claudeConfigDir: "/c"))
        #expect(all == ["allowed_logins": [], "name": "box", "projects": [["path": "/x", "key": "k"]], "claude_config_dir": "/c"])
    }

    static let realCheck = #"""
        {"claude": {"dir": "/Users/you/.claude", "from_env": false, "message": "Claude Code's folder: /Users/you/.claude", "notes": [], "state": "ok"},
         "config": {"allowed_logins": ["you@example.com"], "error": null, "exists": true, "listen": "127.0.0.1:8742", "name": "macbook", "projects": [{"key": "app", "path": "/Users/you/app"}], "readable": true},
         "config_path": "/Users/you/.config/pocketfold/config.toml",
         "folders": [{"ago": "6 days ago", "display": "~/app", "in_config": true, "last_used": "2026-12-08T16:22:58Z", "path": "/Users/you/app"}],
         "herdr": {"claude_integration": false, "cli": "herdr", "message": "herdr is running.", "notes": ["herdr's Claude Code integration isn't installed."], "on_path": true, "running": true, "socket": "/Users/you/.config/herdr/herdr.sock", "socket_is_default": true, "state": "ok"},
         "serve": {"message": "It forwards to the backend.", "notes": [], "ours": true, "state": "ok", "target": "http://127.0.0.1:8742"},
         "service": {"exe": "/Users/you/.local/bin/pocketfold", "file": "/Users/you/Library/LaunchAgents/x.plist", "installed": true, "log": "/Users/you/Library/Logs/pocketfold.log", "message": "Running, starts when you log in.", "notes": [], "problem": null, "running": true, "service_exe": "/Users/you/.local/bin/pocketfold", "started_by": "service", "state": "ok"},
         "suggested_name": "macbook",
         "tailscale": {"backend_state": "Running", "cli": "/Applications/Tailscale.app/Contents/MacOS/Tailscale", "host": "macbook.tail1234.ts.net", "https": true, "installed": true, "login": "you@example.com", "message": "Tailscale is connected.", "notes": [], "problem": null, "problems": [], "running": true, "serve_allowed": true, "signed_in": true, "state": "ok", "tagged": false, "tailnet": "tail1234"},
         "version": "0.2.1"}
        """#
}
