import Foundation
import Observation

/// What the app remembers: that setup is done, with which copy of the app, and whether the user
/// turned the server off. (The window's position is AppKit's.)
@MainActor
protocol SetupStore: AnyObject {
    var setupDone: Bool { get set }
    /// The path of the backend that setup started.
    var setupProgram: String? { get set }
    /// The user's last choice was Turn off, so opening Pocket leaves the server off.
    var turnedOff: Bool { get set }
}

final class DefaultsStore: SetupStore {
    private let defaults: UserDefaults
    init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    var setupDone: Bool {
        get { defaults.bool(forKey: "setupDone") }
        set { defaults.set(newValue, forKey: "setupDone") }
    }
    var setupProgram: String? {
        get { defaults.string(forKey: "setupProgram") }
        set { defaults.set(newValue, forKey: "setupProgram") }
    }
    var turnedOff: Bool {
        get { defaults.bool(forKey: "turnedOff") }
        set { defaults.set(newValue, forKey: "turnedOff") }
    }
}

final class MemoryStore: SetupStore {
    var setupDone: Bool
    var setupProgram: String?
    var turnedOff: Bool
    init(setupDone: Bool, turnedOff: Bool = false) { (self.setupDone, self.turnedOff) = (setupDone, turnedOff) }
}

/// The menu bar's state and its actions.
@MainActor @Observable
final class AppModel {
    let backend: Backend
    let program: URL
    private(set) var setupDone: Bool
    private(set) var status: StatusAnswer?
    private(set) var error: BackendError?
    /// What the server is being asked to do now.
    private var working: Work?
    var busy: Bool { working != nil }
    /// macOS opens Pocket at login.
    private var iconAtLogin: Bool
    /// Says something that went wrong while turning the server on or off: a title and a sentence.
    @ObservationIgnored var notify: (String, String) -> Void = { _, _ in }

    private let store: any SetupStore
    private let loginItem: any LoginItem
    /// Counts the clicks, so an answer from before one is told from one after it.
    @ObservationIgnored private var changes = 0
    /// Until the first answer, or the first click on the menu's on and off.
    @ObservationIgnored private var isOpening = true
    @ObservationIgnored private var isQuitting = false

    static let statusEvery = Duration.seconds(5)

    init(backend: Backend, program: URL, store: any SetupStore, loginItem: any LoginItem) {
        self.backend = backend
        self.program = program
        self.store = store
        self.loginItem = loginItem
        setupDone = store.setupDone
        iconAtLogin = loginItem.isOn
    }

    var atLogin: AtLogin { AtLogin(icon: iconAtLogin, server: status?.serverAtLogin) }

    var menu: MenuContent {
        MenuContent(
            setupDone: setupDone, status: status, error: error, atLogin: atLogin, busy: busy,
            starting: working == .start)
    }

    func poll() async {
        while !Task.isCancelled {
            await refresh()
            await startAfterOpening()
            try? await Task.sleep(for: Self.statusEvery)
        }
    }

    func refresh() async {
        // An answer from before a click must not cover the one after it.
        guard !busy else { return }
        let before = changes
        // It can change in System Settings too.
        lookAtLoginItem()
        do {
            let answer = try await backend.status()
            if changes == before { (status, error) = (answer, nil) }
        } catch {
            if changes == before { self.error = error }
        }
    }

    /// Quit Pocket stopped the server, so opening Pocket brings it back, once: not when the user
    /// had turned it off, and a start that failed is left to the menu.
    private func startAfterOpening() async {
        guard isOpening, error == nil, let status else { return }
        isOpening = false
        guard status.state == "stopped", setupDone, !store.turnedOff, !backend.isReadOnly else { return }
        await turnOn()
    }

    func turnOn() async { await power(.start, backend.start, failed: "Pocket didn't turn on") }
    func turnOff() async { await power(.stop, backend.stop, failed: "Pocket didn't turn off") }
    func tryAgain() async { await power(.restart, backend.restart, failed: "Pocket didn't start") }

    private enum Work { case start, stop, restart, atLogin }

    private func power(
        _ what: Work, _ command: () async throws(BackendError) -> StatusAnswer, failed title: String
    ) async {
        guard !busy, !isQuitting else { return }
        (working, isOpening) = (what, false)
        changes += 1
        defer { working = nil }
        store.turnedOff = what == .stop
        do {
            let answer = try await command()
            (status, error) = (answer, nil)
            // The menu's lines say what's in the way of a server that should run. A stop that
            // didn't stop, or a start that left it stopped, says so only here.
            if answer.ok == false, what == .stop || answer.state == "stopped" { notify(title, answer.result ?? answer.message ?? "") }
        } catch {
            notify(title, error.message)
        }
    }

    /// Quit Pocket stops the server too. Before setup is done it only quits: a server that runs
    /// then is an earlier terminal install, which this app hasn't taken over.
    func stopForQuit() async {
        isQuitting = true
        // A start that still runs would otherwise bring the server back after the stop.
        while busy { try? await Task.sleep(for: .milliseconds(50)) }
        guard setupDone, error != .tooOld else { return }
        _ = try? await backend.stop()
    }

    /// "Start when I log in", for the server and then the icon. Neither starts or stops anything
    /// now. When the server's half fails, the icon's stays as it was; when the icon's half fails,
    /// the switch shows what is true then, and the same click tries again.
    func setAtLogin(_ on: Bool) async {
        // `start` and `at-login` both use the service's file.
        while busy { try? await Task.sleep(for: .milliseconds(50)) }
        guard !isQuitting else { return }
        working = .atLogin
        changes += 1
        defer { working = nil }
        let title = "“Start when I log in” didn't change"
        // Without a service there's only the icon. A read-only run asks anyway, to be refused.
        if backend.isReadOnly || status?.serverAtLogin == !on {
            do {
                let answer = try await backend.serviceAtLogin(on)
                status?.startsAtLogin = answer.startsAtLogin ?? on
            } catch {
                return notify(title, error.message)
            }
        }
        do {
            try loginItem.set(on)
        } catch {
            let now = on ? "Pocket doesn't open when you log in." : "Pocket still opens when you log in."
            notify(title + " completely", now + " " + error.localizedDescription)
        }
        lookAtLoginItem()
    }

    private func lookAtLoginItem() {
        let now = loginItem.isOn
        if now != iconAtLogin { iconAtLogin = now }
    }

    /// The log file `check` names.
    func logFile() async -> URL? {
        guard let path = try? await backend.check().service?.log else { return nil }
        return URL(filePath: path)
    }

    func makeSetup() -> SetupModel {
        let setup = SetupModel(backend: backend, program: program, firstTime: !setupDone)
        setup.atLoginNow = { [weak self] in
            guard let self, setupDone else { return .on }
            // Nothing known about the server yet: leave its setting alone.
            return status == nil && !iconAtLogin ? .serverOnly : atLogin
        }
        setup.onServerRuns = { [weak self] status in
            guard let self else { return }
            if !busy {
                changes += 1
                (self.status, error) = (status, nil)
            }
            store.setupDone = true
            store.setupProgram = program.path
            store.turnedOff = false
            setupDone = true
        }
        // Its own task: closing the window must not cut it short.
        setup.onAtLogin = { [weak self] on in await Task { await self?.setAtLogin(on) }.value }
        return setup
    }
}
