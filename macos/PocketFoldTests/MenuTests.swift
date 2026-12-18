import Foundation
import Testing

@testable import PocketFold

struct MenuContentTests {
    private func menu(_ json: String, done: Bool = true) throws -> MenuContent {
        let status: StatusAnswer = try Backend.read(ProgramOutput(exitCode: 0, stdout: Data(json.utf8)))
        return MenuContent(setupDone: done, status: status, atLogin: .on)
    }

    private func labels(_ menu: MenuContent) -> [String] {
        menu.entries.map {
            switch $0 {
            case .title(let t), .detail(let t): t
            case .separator: "-"
            case .item(_, let label, let tick, _): label + (tick == .on ? " ✓" : tick == .mixed ? " –" : "")
            }
        }
    }

    private static let common = ["Pairing code…", "Start when I log in ✓", "Settings…", "Open log", "-", "Quit Pocket"]

    @Test func on() throws {
        let menu = try menu(Canned.statusOK)
        #expect(menu.icon == .awake)
        #expect(labels(menu) == ["Pocket is on", "macbook · 3 Claude Code sessions", "-", "Turn off"] + Self.common)
        #expect(labels(try self.menu(#"{"state": "ok", "sessions": 1, "name": null, "host": "a.b.ts.net"}"#))[1] == "a · 1 Claude Code session")
        #expect(labels(try self.menu(#"{"name": "macbook", "state": "ok", "sessions": null}"#))[1] == "macbook")
    }

    @Test func off() throws {
        let menu = try menu(Canned.statusStopped)
        #expect(menu.icon == .asleep)
        #expect(labels(menu) == ["Pocket is off", "Your phone can't reach this Mac until you turn it on.", "-", "Turn on"] + Self.common)
    }

    @Test func starting() throws {
        let status: StatusAnswer = try Backend.read(ProgramOutput(exitCode: 0, stdout: Data(Canned.statusStopped.utf8)))
        let menu = MenuContent(setupDone: true, status: status, atLogin: .on, busy: true, starting: true)
        #expect(menu.icon == .asleep)
        #expect(labels(menu) == ["Pocket is starting", "Your phone can connect in a moment.", "-", "Turn on"] + Self.common)
        #expect(menu.entries.contains(.item(.turnOn, "Turn on", enabled: false)))
    }

    @Test func needsYou() throws {
        let menu = try menu(Canned.herdrOffStatus)
        #expect(menu.icon == .alert)
        #expect(labels(menu) == ["herdr isn't running", "Start herdr and Pocket picks it up by itself.", "-", "Try again", "Turn off"] + Self.common)
        #expect(labels(try self.menu(Canned.statusProblem("port_busy", "Something else listens.")))[1] == "Something else listens.")
    }

    /// The login switch over the icon's half and the server's, which the menu's status gives.
    @Test(arguments: [
        (true, "true", "Start when I log in ✓"), (false, "false", "Start when I log in"),
        // Pocket opens and starts the server: that's on.
        (true, "false", "Start when I log in ✓"), (true, "null", "Start when I log in ✓"),
        (false, "true", "Start when I log in (server only) –"),
    ])
    func theLoginSwitch(icon: Bool, server: String, label: String) throws {
        let json = #"{"state": "ok", "service_installed": \#(server != "null"), "starts_at_login": \#(server)}"#
        let status: StatusAnswer = try Backend.read(ProgramOutput(exitCode: 0, stdout: Data(json.utf8)))
        let atLogin = AtLogin(icon: icon, server: status.serverAtLogin)
        #expect(labels(MenuContent(setupDone: true, status: status, atLogin: atLogin)).contains(label))
    }

    /// Before 0.2.5 nothing says it, and an installed service starts at login.
    @Test func theLoginSwitchWithAnOlderBackend() throws {
        func half(_ json: String) throws -> Bool? {
            let status: StatusAnswer = try Backend.read(ProgramOutput(exitCode: 0, stdout: Data(json.utf8)))
            return status.serverAtLogin
        }
        #expect(try half(#"{"state": "ok", "service_installed": true}"#) == true)
        #expect(try half(#"{"state": "stopped", "service_installed": false}"#) == nil)
    }

    @Test func theLoginSwitchWaits() throws {
        let off = MenuContent.Entry.item(.startAtLogin, "Start when I log in", enabled: false)
        #expect(MenuContent(setupDone: true, status: nil).entries.contains(off))
        let status: StatusAnswer = try Backend.read(ProgramOutput(exitCode: 0, stdout: Data(Canned.statusOK.utf8)))
        #expect(MenuContent(setupDone: true, status: status, busy: true).entries.contains(off))
    }

    @Test func beforeSetup() throws {
        #expect(labels(try menu(Canned.statusOK, done: false)) == ["Set up this Mac…", "-", "Quit Pocket"])
    }

    @Test func tooOld() {
        let menu = MenuContent(setupDone: true, status: nil, error: .tooOld)
        #expect(labels(menu) == ["Pocket's server is too old for this app.", "-", "Quit Pocket"])
    }

    @Test(arguments: [MenuContent.Icon.awake, .asleep, .alert])
    func iconRowsAreEven(_ icon: MenuContent.Icon) {
        let rows = MenuBarIcon.rows(icon)
        #expect(rows.count == 11)
        #expect(rows.allSatisfy { $0.count == 18 })
    }
}

@MainActor
struct AppModelTests {
    private func app(_ change: [String: [StandIn.Answer]] = [:], done: Bool = true) -> (AppModel, StandIn, MemoryStore, MemoryLoginItem) {
        let standIn = StandIn(Canned.allWell.merging(change) { $1 })
        let (store, login) = (MemoryStore(setupDone: done), MemoryLoginItem())
        return (AppModel(backend: Backend(runner: standIn), program: Canned.program, store: store, loginItem: login), standIn, store, login)
    }

    @Test func offAndOn() async {
        let (app, standIn, _, _) = app()
        await app.refresh()
        #expect(app.menu.icon == .awake)
        await app.turnOff()
        #expect(app.menu.icon == .asleep)
        await app.turnOn()
        #expect(app.menu.icon == .awake)
        #expect(await standIn.called() == ["status", "stop", "start"])
    }

    @Test func aStopThatDidNotStopSaysWhy() async {
        let (app, _, _, _) = app(["stop": [.ok(#"{"ok": false, "result": "Stop it where it runs.", "state": "ok"}"#)]])
        var said: [String] = []
        app.notify = { said = [$0, $1] }
        await app.turnOff()
        #expect(said == ["Pocket didn't turn off", "Stop it where it runs."])
    }

    /// Quitting before setup must not stop a server from an earlier terminal install.
    @Test func quitStopsOnlyItsOwnServer() async {
        let (before, standInBefore, _, _) = app(done: false)
        await before.stopForQuit()
        #expect(await standInBefore.called().isEmpty)
        let (after, standInAfter, _, _) = app()
        await after.stopForQuit()
        #expect(await standInAfter.called() == ["stop"])
    }

    /// Opens Pocket over a server that answers `status`, and waits until it has had its chance to
    /// start it.
    private func opened(_ app: AppModel) async {
        let poll = Task { await app.poll() }
        try? await Task.sleep(for: .milliseconds(200))
        poll.cancel()
        await poll.value
    }

    private static let stopped = ["status": [StandIn.Answer.ok(Canned.statusStopped)]]

    @Test func openingStartsAStoppedServer() async {
        let (app, standIn, store, _) = app(Self.stopped)
        await opened(app)
        #expect(await standIn.called() == ["status", "start"])
        #expect(app.menu.icon == .awake)
        #expect(!store.turnedOff)
        // Only opening does it: later it stays the user's.
        await opened(app)
        #expect(await standIn.called() == ["status", "start", "status"])
    }

    @Test(arguments: [Canned.statusOK, Canned.herdrOffStatus])
    func openingLeavesAServerThatIsNotStopped(status: String) async {
        let (app, standIn, _, _) = app(["status": [.ok(status)]])
        await opened(app)
        #expect(await standIn.called() == ["status"])
    }

    @Test func openingBeforeSetupStartsNothing() async {
        let (app, standIn, _, _) = app(Self.stopped, done: false)
        await opened(app)
        #expect(await standIn.called() == ["status"])
    }

    /// Turn off, Quit and open again: it stays off. Turn on, Quit and open again: it comes back.
    @Test func openingKeepsTheLastChoice() async {
        let (first, standIn, store, login) = app(Self.stopped)
        func reopened() -> AppModel {
            AppModel(backend: Backend(runner: standIn), program: Canned.program, store: store, loginItem: login)
        }
        await first.turnOff()
        await first.stopForQuit()
        #expect(store.turnedOff)
        let second = reopened()
        await opened(second)
        #expect(second.menu.icon == .asleep)
        #expect(await standIn.called() == ["stop", "stop", "status"])
        await second.turnOn()
        await second.stopForQuit()
        #expect(!store.turnedOff)
        await opened(reopened())
        #expect(await standIn.called() == ["stop", "stop", "status", "start", "stop", "status", "start"])
    }

    @Test func setupTurnsItOnAgain() async {
        let (app, _, store, _) = app()
        await app.turnOff()
        await app.makeSetup().turnOn()
        #expect(!store.turnedOff)
    }

    /// The first look gives no answer: the next one that does decides.
    @Test func openingWaitsForAnAnswer() async {
        let (app, standIn, _, _) = app(["status": [.ok("?"), .ok(Canned.statusStopped)]])
        await opened(app)
        #expect(await standIn.called() == ["status"])
        await opened(app)
        #expect(await standIn.called() == ["status", "status", "start"])
    }

    /// The same as a Turn on that fails, and it isn't tried again by itself.
    @Test(arguments: [
        StandIn.Answer.no("failed", "launchctl said no."),
        .ok(#"{"ok": false, "result": "launchctl said no.", "state": "stopped", "problem": "stopped"}"#),
    ])
    func aStartThatFailsSaysSoOnce(answer: StandIn.Answer) async {
        let (app, standIn, _, _) = app(Self.stopped.merging(["start": [answer]]) { $1 })
        var said: [String] = []
        app.notify = { said += [$0, $1] }
        await opened(app)
        await opened(app)
        #expect(said == ["Pocket didn't turn on", "launchctl said no."])
        #expect(await standIn.called() == ["status", "start", "status"])
        #expect(app.menu.entries.contains(.item(.turnOn, "Turn on")))
    }

    /// herdr is off, say: the menu's lines say it, without an alert.
    @Test func aStartThatNeedsTheUserShowsInTheMenu() async {
        let (app, _, _, _) = app(Self.stopped.merging(["start": [.ok(Canned.herdrOffStatus)]]) { $1 })
        var said: [String] = []
        app.notify = { said += [$0, $1] }
        await opened(app)
        #expect(said.isEmpty)
        #expect(app.menu.entries.first == .title("herdr isn't running"))
    }

    @Test func theChoiceIsKeptInTheDefaults() throws {
        let name = "pocket-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(!DefaultsStore(defaults).turnedOff)
        DefaultsStore(defaults).turnedOff = true
        #expect(DefaultsStore(defaults).turnedOff)
    }

    @Test func setupDoneIsRemembered() async {
        let (app, _, store, login) = app(done: false)
        let setup = app.makeSetup()
        #expect(setup.step == .welcome)
        #expect(setup.atLogin == .on)
        await setup.turnOn()
        #expect(store.setupDone)
        #expect(store.setupProgram == Canned.program.path)
        #expect(login.isOn)
        #expect(app.atLogin == .on)
        #expect(app.makeSetup().step == .check)
    }

    // MARK: Start when I log in

    private static func status(_ server: Bool) -> StandIn.Answer {
        .ok(#"{"state": "ok", "running": true, "service_installed": true, "starts_at_login": \#(server)}"#)
    }

    /// Both halves, and nothing that starts or stops the server.
    @Test func theSwitchFlipsBothHalves() async {
        let (app, standIn, _, login) = app(["status": [Self.status(true)]])
        login.set(true)
        await app.refresh()
        #expect(app.atLogin == .on)
        await app.setAtLogin(false)
        #expect(app.atLogin == .off)
        #expect(!login.isOn)
        await app.setAtLogin(true)
        #expect(app.atLogin == .on)
        #expect(login.isOn)
        #expect(await standIn.called() == ["status", "service at-login off", "service at-login on"])
    }

    /// What another program changed shows at the next look.
    @Test func theSwitchFollowsThisMac() async {
        let (app, _, _, login) = app(["status": [Self.status(true), Self.status(false)]])
        login.set(true)
        await app.refresh()
        #expect(app.atLogin == .on)
        login.set(false)
        await app.refresh()
        #expect(app.atLogin == .off)
    }

    @Test func serverOnlyBecomesOn() async {
        let (app, standIn, _, login) = app(["status": [Self.status(true)]])
        await app.refresh()
        #expect(app.atLogin == .serverOnly)
        await app.setAtLogin(true)
        #expect(app.atLogin == .on)
        #expect(login.isOn)
        // That half was on already.
        #expect(await standIn.called() == ["status"])
    }

    @Test func theServersHalfFails() async {
        let (app, _, _, login) = app(["status": [Self.status(true)], "service at-login off": [.no("write_failed", "Disk full.")]])
        login.set(true)
        var said: [String] = []
        app.notify = { said += [$0, $1] }
        await app.refresh()
        await app.setAtLogin(false)
        #expect(said == ["“Start when I log in” didn't change", "Disk full."])
        #expect(login.isOn)
        #expect(app.atLogin == .on)
        #expect(!app.busy)
    }

    private final class StuckLoginItem: LoginItem {
        struct No: LocalizedError { var errorDescription: String? { "macOS said no." } }
        let isOn: Bool
        init(isOn: Bool) { self.isOn = isOn }
        func set(_ on: Bool) throws { throw No() }
    }

    /// The switch shows what is true then, and the same click tries again.
    @Test(arguments: [true, false])
    func theIconsHalfFails(on: Bool) async {
        let standIn = StandIn(Canned.allWell.merging(["status": [Self.status(!on)]]) { $1 })
        let app = AppModel(
            backend: Backend(runner: standIn), program: Canned.program, store: MemoryStore(setupDone: true),
            loginItem: StuckLoginItem(isOn: !on))
        var said: [String] = []
        app.notify = { said += [$0, $1] }
        await app.refresh()
        await app.setAtLogin(on)
        #expect(said == [
            "“Start when I log in” didn't change completely",
            (on ? "Pocket doesn't open when you log in." : "Pocket still opens when you log in.") + " macOS said no.",
        ])
        #expect(app.atLogin == (on ? .serverOnly : .on))
        #expect(await standIn.called() == ["status", "service at-login \(on ? "on" : "off")"])
    }

    /// Off needs the command, which an older backend doesn't know. Nothing changes then.
    @Test func anOlderBackendCantSwitchItOff() async {
        let (app, _, _, login) = app([
            "status": [.ok(#"{"state": "ok", "service_installed": true}"#)], "service at-login off": [.usage],
        ])
        login.set(true)
        var said: [String] = []
        app.notify = { said.append($1) }
        await app.refresh()
        await app.setAtLogin(false)
        #expect(said == [BackendError.tooOldMessage])
        #expect(app.atLogin == .on)
        // The rest of the menu still works.
        #expect(app.error == nil)
    }

    @Test func withoutAServiceThereIsOnlyTheIcon() async {
        let (app, standIn, _, login) = app(["status": [.ok(#"{"state": "stopped", "service_installed": false, "starts_at_login": null}"#)]])
        await app.refresh()
        await app.setAtLogin(true)
        #expect(login.isOn)
        await app.setAtLogin(false)
        #expect(!login.isOn)
        #expect(await standIn.called() == ["status"])
    }

    @Test func setupWithTheBoxOff() async {
        let (app, standIn, _, login) = app(["status": [Self.status(false)]], done: false)
        let setup = app.makeSetup()
        setup.setAtLogin(false)
        await setup.turnOn()
        #expect(await standIn.called() == ["serve", "service install --at-login off", "status"])
        #expect(!login.isOn)
        #expect(setup.atLogin == .off)
        #expect(app.atLogin == .off)
    }

    /// The box changed after the service was installed, while it wasn't running yet.
    @Test func theBoxChangesWhileTheServerStarts() async throws {
        let off = StandIn.Answer.ok(Canned.herdrOffStatus)
        let (app, standIn, _, login) = app(["status": [off, off, Self.status(true)]], done: false)
        let setup = app.makeSetup()
        let work = Task { await setup.turnOn() }
        while !setup.server.opens { try await Task.sleep(for: .milliseconds(5)) }
        setup.setAtLogin(false)
        #expect(!(await standIn.called().contains("service at-login off")))
        await work.value
        #expect(await standIn.called().last == "service at-login off")
        #expect(!login.isOn)
        #expect(setup.atLogin == .off)
    }

    /// Going through Settings again leaves a half-on switch as it is, unless it's clicked.
    @Test func settingsKeepServerOnly() async {
        let (app, standIn, _, login) = app(["status": [Self.status(true)]])
        // Before the first answer too.
        #expect(app.makeSetup().atLogin == .serverOnly)
        await app.refresh()
        let setup = app.makeSetup()
        await setup.turnOn()
        #expect(setup.atLogin == .serverOnly)
        #expect(!login.isOn)
        #expect(await standIn.called() == ["status", "serve", "service install", "status"])
        setup.setAtLogin(true)
        while setup.atLogin != .on || !login.isOn { await Task.yield() }
        #expect(app.atLogin == .on)
    }
}

/// The real runner, with a shell script in the program's place.
struct ProcessRunnerTests {
    private func program(_ script: String) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path: "pocket-fake-\(UUID().uuidString)")
        try "#!/bin/sh\n\(script)\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }

    @Test func argumentsStdinAndExitCode() async throws {
        let runner = ProcessRunner(program: try program(#"echo "$@"; cat; exit 1"#))
        let settings = ConfigureSettings(allowedLogins: ["a@b.c"], name: nil, projects: [])
        let out = try await runner.run(.configure(settings))
        #expect(out.exitCode == 1)
        let text = String(decoding: out.stdout, as: UTF8.self)
        #expect(text.hasPrefix("configure --json --stdin\n{"))
        #expect(text.contains("a@b.c"))
    }

    /// Tailscale's program needs the variable when the app wasn't started from a terminal; the
    /// rest of the environment stays.
    @Test func theProgramsEnvironment() async throws {
        let runner = ProcessRunner(program: try program("/usr/bin/env"))
        let out = String(decoding: try await runner.run(.check).stdout, as: UTF8.self)
        let lines = out.split(separator: "\n")
        #expect(lines.contains("TAILSCALE_BE_CLI=1"))
        let home = try #require(ProcessInfo.processInfo.environment["HOME"])
        #expect(lines.contains("HOME=\(home)"))
    }

    @Test func moreThanAPipeHolds() async throws {
        let runner = ProcessRunner(program: try program("head -c 300000 /dev/zero"))
        #expect(try await runner.run(.check).stdout.count == 300_000)
    }

    @Test func aProgramThatIgnoresStdin() async throws {
        let runner = ProcessRunner(program: try program("exit 2"))
        let settings = ConfigureSettings(allowedLogins: [String(repeating: "x", count: 200_000)], name: nil, projects: [])
        #expect(try await runner.run(.configure(settings)).exitCode == 2)
    }

    @Test func aLookThatHangsIsStopped() async throws {
        let runner = ProcessRunner(program: try program("exec sleep 30"), lookTimeout: 0.2)
        #expect(try await runner.run(.status).exitCode != 0)
    }

    @Test func readOnlyRefusesChanges() async throws {
        let runner = ProcessRunner(program: try program("echo {}"), readOnly: true)
        for command in [
            PocketCommand.start, .stop, .restart, .serviceInstall(atLogin: nil), .serviceInstall(atLogin: false),
            .serviceAtLogin(true), .serviceAtLogin(false), .serve(replace: false),
        ] {
            await #expect(throws: ProcessRunner.Problem.refused) { try await runner.run(command) }
        }
        #expect(try await runner.run(.check).exitCode == 0)
    }

    /// A read-only run over a program that writes down how it was called.
    private func readOnlyBackend(status: String = Canned.statusOK) throws -> (Backend, called: () throws -> Set<String>) {
        let log = FileManager.default.temporaryDirectory.appending(path: "pocket-calls-\(UUID().uuidString)")
        let answers = ["check": Canned.check(), "status": status, "pair": Canned.pair]
            .map { "\($0)) cat <<'E'\n\($1)\nE\n;;" }.joined(separator: "\n")
        let program = try program("echo \"$@\" >> '\(log.path)'\ncase \"$1\" in\n\(answers)\nesac")
        return (
            Backend(runner: ReadOnlyRunner(program: program), isReadOnly: true),
            { Set(try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)) }
        )
    }

    /// Setup goes to the end, also where no server runs, and only the looking commands reach the
    /// program.
    @MainActor @Test(arguments: [Canned.statusOK, Canned.statusStopped, Canned.herdrOffStatus])
    func aReadOnlyRunGoesToTheEnd(status: String) async throws {
        let (backend, called) = try readOnlyBackend(status: status)
        let setup = SetupModel(backend: backend, program: Canned.program, firstTime: true)
        #expect(setup.isReadOnly)
        setup.goOn()
        await setup.refreshCheck()
        setup.goOn()
        #expect(setup.step == .who)
        setup.goOn()
        await setup.work?.value
        #expect(setup.whoError == nil)
        #expect(setup.step == .turnOn)
        #expect(setup.share == .done)
        #expect(setup.server == .done)
        setup.setAtLogin(false)
        #expect(setup.atLogin == .off)
        setup.goOn()
        #expect(setup.step == .phone)
        await setup.refreshPairing()
        // The program's own answer, not a made-up one.
        #expect(setup.pairing?.link == "pocketfold://add?host=macbook.tail1234.ts.net&name=macbook")
        #expect(try called() == ["check --json", "status --json", "pair --json"])
    }

    @MainActor @Test func theMenuSaysAReadOnlyRunChangedNothing() async throws {
        let (backend, called) = try readOnlyBackend()
        let app = AppModel(
            backend: backend, program: Canned.program, store: MemoryStore(setupDone: true), loginItem: MemoryLoginItem())
        var said: [String] = []
        app.notify = { said.append($1) }
        await app.refresh()
        await app.turnOn()
        await app.turnOff()
        await app.tryAgain()
        await app.setAtLogin(true)
        await app.setAtLogin(false)
        #expect(app.atLogin == .serverOnly)
        await app.stopForQuit()
        #expect(said == Array(repeating: "Read-only run: nothing was changed.", count: 5))
        #expect(try called() == ["status --json"])
    }

    /// Quitting while the server still starts: the stop comes after the start, not beside it.
    @MainActor @Test func quitWaitsForAStart() async throws {
        let log = FileManager.default.temporaryDirectory.appending(path: "pocket-calls-\(UUID().uuidString)")
        let program = try program("""
            echo "$1" >> '\(log.path)'
            [ "$1" = start ] && sleep 0.5 && echo started >> '\(log.path)'
            echo '\(Canned.statusStopped)'
            """)
        let app = AppModel(
            backend: Backend(runner: ProcessRunner(program: program)), program: program,
            store: MemoryStore(setupDone: true), loginItem: MemoryLoginItem())
        let start = Task { await app.turnOn() }
        while !FileManager.default.fileExists(atPath: log.path) { try await Task.sleep(for: .milliseconds(10)) }
        await app.stopForQuit()
        await start.value
        await app.turnOn()
        #expect(try String(contentsOf: log, encoding: .utf8) == "start\nstarted\nstop\n")
    }

    /// Opening a read-only run over a stopped server starts nothing and says nothing.
    @MainActor @Test func openingAReadOnlyRunStartsNothing() async throws {
        let (backend, called) = try readOnlyBackend(status: Canned.statusStopped)
        let app = AppModel(
            backend: backend, program: Canned.program, store: MemoryStore(setupDone: true), loginItem: MemoryLoginItem())
        var said: [String] = []
        app.notify = { said.append($1) }
        let poll = Task { await app.poll() }
        while app.status == nil { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(200))
        poll.cancel()
        await poll.value
        #expect(said.isEmpty)
        #expect(try called() == ["status --json"])
    }

    @Test func aMissingProgramIsUnreadable() async {
        let backend = Backend(runner: ProcessRunner(program: URL(filePath: "/no/such/program")))
        await #expect(throws: BackendError.unreadable) { _ = try await backend.status() }
    }
}

struct CommandTests {
    @Test func theLoginSettingsArguments() {
        #expect(PocketCommand.serviceInstall(atLogin: true).arguments == ["service", "install", "--at-login", "on", "--json"])
        #expect(PocketCommand.serviceInstall(atLogin: false).arguments == ["service", "install", "--at-login", "off", "--json"])
        #expect(PocketCommand.serviceInstall(atLogin: nil).arguments == ["service", "install", "--json"])
        #expect(PocketCommand.serviceAtLogin(true).arguments == ["service", "at-login", "on", "--json"])
        #expect(PocketCommand.serviceAtLogin(false).arguments == ["service", "at-login", "off", "--json"])
        #expect(PocketCommand.serviceAtLogin(false).changesThisMac)
    }
}
