import Foundation
import Testing

@testable import PocketFold

private func decode<A: Decodable>(_ json: String) throws -> A {
    try Backend.read(ProgramOutput(exitCode: 0, stdout: Data(json.utf8)))
}

struct CheckListTests {
    private func list(_ json: String) throws -> CheckList { CheckList(try decode(json), program: Canned.program) }

    @Test func allWellGoesOn() throws {
        let list = try list(Canned.check())
        #expect(list.canContinue)
        #expect(!list.hasEarlierInstall)
        #expect(list.rows.map(\.mark) == [.ok, .ok, .ok, .ok])
        #expect(list.rows[2].detail == .plain("connected as you@example.com"))
    }

    @Test func herdrDoesNotBlock() throws {
        let off = try list(Canned.check(herdr: Canned.herdrOff))
        #expect(off.canContinue)
        #expect(off.rows[1].detail == .badge("NOT RUNNING"))
        #expect(off.rows[1].sentences.last == "You can go on. The server starts answering once herdr runs.")
        let missing = try list(Canned.check(herdr: Canned.herdrMissing))
        #expect(missing.canContinue)
        #expect(missing.rows[1].detail == .badge("NOT FOUND"))
        #expect(missing.rows[1].sentences == ["You can go on. The server starts answering once herdr runs."])
    }

    @Test(arguments: [
        Canned.check(claude: Canned.claudeMissing),
        Canned.check(tailscale: Canned.tailscaleMissing),
        Canned.check(tailscale: Canned.tailscaleOff),
        Canned.check(tailscale: Canned.tailscaleDown("unknown", "It didn't run.")),
        Canned.check(tailscale: Canned.tailscaleDown("a_new_code", "Something new.")),
        Canned.check(tailscale: Canned.tailscale([Canned.httpsOff])),
        Canned.check(tailscale: Canned.tailscale([Canned.tagged])),
        Canned.check(tailscale: Canned.tailscale([(code: "no_name", sentence: "No name."), Canned.httpsOff])),
        "{}",
    ])
    func theseBlock(_ json: String) throws {
        #expect(try !list(json).canContinue)
    }

    @Test func certificatesWaitForTailscale() throws {
        let off = try list(Canned.check(tailscale: Canned.tailscaleOff))
        #expect(off.rows[2].detail == .badge("NOT SIGNED IN"))
        #expect(off.rows[2].action == .openTailscale)
        #expect(off.rows[3].mark == .later)
        #expect(off.rows[3].detail == .plain("checked after Tailscale"))
    }

    @Test(arguments: [
        ("not_installed", "NOT INSTALLED", nil),
        ("signed_out", "NOT SIGNED IN", "Open Tailscale and sign in. Use the same account as on your phone."),
        ("not_running", "NOT CONNECTED", "Open Tailscale."),
        ("switched_off", "NOT CONNECTED", "Tailscale is off. Open Tailscale and switch it on."),
        ("not_connected", "NOT CONNECTED", "Tailscale is off. Open Tailscale and switch it on."),
        ("starting", "NOT CONNECTED", "The backend's sentence."),
        ("needs_machine_approval", "NEEDS APPROVAL", "The backend's sentence."),
        ("unknown", "NEEDS YOU", "The backend's sentence."),
        ("a_new_code", "NEEDS YOU", "The backend's sentence."),
    ] as [(String, String, String?)])
    func notConnected(_ code: String, _ badge: String, _ sentence: String?) throws {
        let list = try list(Canned.check(tailscale: Canned.tailscaleDown(code, "The backend's sentence.")))
        #expect(list.rows[2].detail == .badge(badge))
        #expect(list.rows[2].sentences == [sentence].compactMap(\.self))
        #expect(list.rows[3].detail == .plain("checked after Tailscale"))
        #expect(!list.canContinue)
    }

    /// Two problems can come together; each sentence lands in its own row.
    @Test func sentencesLandInTheirRow() throws {
        let https = try list(Canned.check(tailscale: Canned.tailscale([Canned.httpsOff])))
        #expect(https.rows[2].mark == .ok)
        #expect(https.rows[3].sentences == [Canned.httpsSentence])
        #expect(https.rows[3].action == .adminConsole)
        let both = try list(Canned.check(tailscale: Canned.tailscale([Canned.tagged, Canned.httpsOff])))
        #expect(both.rows[2].sentences == [Canned.taggedSentence])
        #expect(both.rows[3].sentences == [Canned.httpsSentence])
        let tagged = try list(Canned.check(tailscale: Canned.tailscale([Canned.tagged])))
        #expect(tagged.rows[3].detail == .plain("on"))
    }

    @Test func earlierInstall() throws {
        #expect(try list(Canned.check(service: Canned.earlierService)).hasEarlierInstall)
        let own = #"{"installed": true, "service_exe": "\#(Canned.program.path)"}"#
        #expect(try !list(Canned.check(service: own)).hasEarlierInstall)
    }
}

struct WhoFormTests {
    private static let config = #"{"exists": true, "readable": true, "allowed_logins": ["other@example.com"], "name": "box", "projects": [{"key": "app", "path": "/Users/you/code/my-app"}, {"key": "old", "path": "/Users/you/elsewhere"}]}"#

    @Test func freshMac() throws {
        let form = WhoForm(try decode(Canned.check()))
        #expect(form.logins == [.init(login: "you@example.com", isThisMac: true, allowed: true)])
        #expect(form.name == "macbook")
        #expect(form.folders.map(\.ticked) == [false, false, false])
        #expect(form.folders.map(\.ago) == ["2h ago", "yesterday", "4d ago"])
        #expect(form.settings == ConfigureSettings(allowedLogins: ["you@example.com"], name: "macbook", projects: []))
    }

    @Test func existingConfigIsKept() throws {
        let form = WhoForm(try decode(Canned.check(config: Self.config)))
        // This Mac's account is offered, but the config said who may.
        #expect(form.logins.map(\.allowed) == [false, true])
        #expect(form.name == "box")
        // Keys stay, and so does a folder that isn't among the offered ones.
        #expect(form.settings.projects == [
            .init(key: "app", path: "/Users/you/code/my-app"), .init(key: "old", path: "/Users/you/elsewhere"),
        ])
    }

    @Test func tenFoldersAndTheConfigs() throws {
        let many = (0..<30).map { #"{"path": "/f\#($0)"}"# }.joined(separator: ",")
        let form = WhoForm(try decode(#"{"folders": [\#(many)], "config": {"projects": [{"key": "k", "path": "/f20"}]}}"#))
        #expect(form.folders.count == 11)
        #expect(form.folders.last?.path == "/f20")
        #expect(form.folders.last?.ticked == true)
    }

    @Test func adding() throws {
        var form = WhoForm(try decode(Canned.check()))
        form.addLogin("  two@example.com ")
        form.addLogin("two@example.com")
        form.addLogin(" ")
        #expect(form.settings.allowedLogins == ["you@example.com", "two@example.com"])
        form.addFolder(URL(filePath: "/tmp/new folder/", directoryHint: .isDirectory))
        form.addFolder(URL(filePath: "/Users/you/code/website"))
        #expect(form.folders.count == 4)
        #expect(form.settings.projects.map(\.path) == ["/Users/you/code/website", "/tmp/new folder"])
        form.name = "  "
        #expect(form.settings.name == nil)
    }

    @Test func claudeFolderFromTheEnvironmentIsSaved() throws {
        let env = #"{"state": "ok", "dir": "/Users/you/.claude-work", "from_env": true}"#
        #expect(WhoForm(try decode(Canned.check(claude: env))).settings.claudeConfigDir == "/Users/you/.claude-work")
    }

    @Test func errorsBelongToAField() {
        #expect(WhoForm.field(for: "no_logins") == .logins)
        #expect(WhoForm.field(for: "bad_name") == .name)
        #expect(WhoForm.field(for: "bad_project") == .folders)
        #expect(WhoForm.field(for: "write_failed") == .other)
    }
}

@MainActor
struct SetupModelTests {
    private func setup(_ change: [String: [StandIn.Answer]] = [:]) -> (SetupModel, StandIn) {
        let standIn = StandIn(Canned.allWell.merging(change) { $1 })
        let model = SetupModel(
            backend: Backend(runner: standIn), program: Canned.program, firstTime: true,
            pause: { _ in await Task.yield() })
        return (model, standIn)
    }

    private func toWho(_ model: SetupModel) async {
        model.goOn()
        await model.refreshCheck()
        model.goOn()
        #expect(model.step == .who)
    }

    @Test func allTheWay() async {
        let (model, standIn) = setup()
        var (runs, login) = (0, [Bool]())
        model.onServerRuns = { _ in runs += 1 }
        model.onAtLogin = { login.append($0) }
        #expect(model.step == .welcome)
        await toWho(model)
        model.goOn()
        await model.work?.value
        #expect(model.step == .turnOn)
        #expect(model.share == .done)
        #expect(model.server == .done)
        #expect((runs, login) == (1, [true]))
        #expect(await standIn.called() == ["check", "configure", "serve", "service install --at-login on", "status"])
        model.goOn()
        #expect(model.step == .phone)
        await model.refreshPairing()
        #expect(model.pairing?.name == "macbook")
    }

    @Test func checkBlocksContinue() async {
        let (model, _) = setup(["check": [.ok(Canned.check(tailscale: Canned.tailscaleOff)), .ok(Canned.check()), .usage]])
        model.goOn()
        #expect(!model.canContinue)
        await model.refreshCheck()
        #expect(!model.canContinue)
        model.goOn()
        #expect(model.step == .check)
        await model.refreshCheck()
        #expect(model.canContinue)
        await model.refreshCheck()
        #expect(model.isTooOld)
        #expect(!model.canContinue)
    }

    @Test func aBadNameStaysOnWho() async {
        let (model, standIn) = setup(["configure": [.no("bad_name", "Too long."), .ok(Canned.configured)]])
        await toWho(model)
        await model.save()
        #expect(model.step == .who)
        #expect(model.whoError?.field == .name)
        #expect(model.whoError?.message == "Too long.")
        #expect(await !standIn.called().contains("serve"))
        await model.save()
        #expect(model.step == .turnOn)
        #expect(model.whoError == nil)
    }

    @Test func approvalIsPolled() async {
        let notYet = StandIn.Answer.ok(Canned.check(tailscale: Canned.tailscale(serveAllowed: false)))
        let (model, standIn) = setup([
            "serve": [.ok(Canned.serveApproval), .ok(Canned.serveOn)],
            // A check that fails in between is asked again.
            "check": [notYet, .no("x", "y"), notYet, .ok(Canned.check())],
        ])
        await model.turnOn()
        #expect(model.share == .done)
        #expect(model.server == .done)
        #expect(await standIn.called() == [
            "serve", "check", "check", "check", "check", "serve", "service install --at-login on", "status",
        ])
    }

    @Test func goingBackStopsThePolling() async throws {
        let standIn = StandIn(Canned.allWell.merging([
            "serve": [.ok(Canned.serveApproval)],
            "check": [.ok(Canned.check()), .ok(Canned.check(tailscale: Canned.tailscale(serveAllowed: false)))],
        ]) { $1 })
        let model = SetupModel(
            backend: Backend(runner: standIn), program: Canned.program, firstTime: true,
            pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        await toWho(model)
        model.goOn()
        let work = model.work
        while model.share == .next || model.share == .working { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.share == .waiting(URL(string: Canned.approveURL)!))
        #expect(model.canGoBack)
        #expect(!model.canContinue)
        model.goBack()
        await work?.value
        #expect(model.step == .who)
        #expect(await !standIn.called().contains { $0.hasPrefix("service") })
    }

    @Test func takenThenUsedForPocket() async {
        let (model, standIn) = setup(["serve": [.ok(Canned.serveTaken)]])
        await model.turnOn()
        #expect(model.share == .taken(Canned.takenSentence))
        #expect(model.server == .next)
        // Nothing is replaced, or started, without a click.
        #expect(await standIn.called() == ["serve"])
        model.useForPocket()
        await model.work?.value
        #expect(model.share == .done)
        #expect(await standIn.called() == ["serve", "serve --replace", "service install --at-login on", "status"])
    }

    @Test func takenThenLeft() async {
        let (model, standIn) = setup(["serve": [.ok(Canned.serveTaken)]])
        await model.turnOn()
        model.leaveIt()
        await model.work?.value
        #expect(model.share == .left)
        #expect(model.server == .done)
        #expect(await !standIn.called().contains("serve --replace"))
    }

    @Test func busyPortThenTryAgain() async {
        let (model, standIn) = setup(["service install": [Canned.portBusy, .ok(Canned.installed)]])
        var runs = 0
        model.onServerRuns = { _ in runs += 1 }
        model.step = .turnOn
        await model.turnOn()
        guard case .problem(let message) = model.server else { return #expect(Bool(false)) }
        #expect(message.hasPrefix("Something already listens"))
        #expect(runs == 0)
        #expect(!model.canContinue)
        model.tryAgain()
        await model.work?.value
        #expect(model.server == .done)
        #expect(runs == 1)
        // The address was done already.
        #expect(await standIn.called().filter { $0 == "serve" }.count == 1)
    }

    @Test func waitsForHerdr() async {
        let off = StandIn.Answer.ok(Canned.herdrOffStatus)
        let starting = StandIn.Answer.ok(Canned.statusProblem("unknown", "No answer yet."))
        let (model, _) = setup([
            "status": Array(repeating: off, count: 25) + [starting, starting, .ok(Canned.statusOK)]
        ])
        await model.turnOn()
        #expect(model.server == .done)
    }

    @Test func aServerThatNeverAnswers() async {
        let (model, standIn) = setup(["status": [.ok(Canned.statusProblem("unknown", "See the log."))]])
        await model.turnOn()
        #expect(model.server == .problem("See the log."))
        #expect(await standIn.called().filter { $0 == "status" }.count == SetupModel.statusTries)
    }

    @Test func serveErrorShowsItsSentence() async {
        let (model, _) = setup(["serve": [.no("serve_failed", "Tailscale said no."), .ok(Canned.serveOn)]])
        await model.turnOn()
        #expect(model.share == .problem("Tailscale said no."))
        model.tryAgain()
        await model.work?.value
        #expect(model.server == .done)
    }
}
