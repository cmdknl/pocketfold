import Foundation
import Observation

enum SetupStep: Int, Comparable {
    case welcome, check, who, turnOn, phone

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// One of step 3's rows.
enum TurnOnState: Equatable {
    case next, working, done
    /// Tailscale wants the user's OK, at this page.
    case waiting(URL)
    /// The address forwards to something else; the backend's sentence.
    case taken(String)
    /// The user left that as it is.
    case left
    case problem(String)

    /// The row says more under its name, with a button.
    var opens: Bool {
        switch self {
        case .next, .working, .done, .left: false
        case .waiting, .taken, .problem: true
        }
    }
}

/// The setup window: which step, what it shows, and step 3's work.
@MainActor @Observable
final class SetupModel {
    var step: SetupStep

    // 1 CHECK
    private(set) var check: CheckAnswer?
    private(set) var checkError: BackendError?
    private(set) var isChecking = false

    // 2 WHO
    var form: WhoForm?
    private(set) var whoError: (field: WhoForm.Field, message: String)?
    private(set) var isSaving = false

    // 3 TURN ON
    private(set) var share = TurnOnState.next
    private(set) var server = TurnOnState.next
    /// Sentences `service install` added to a good answer.
    private(set) var warnings: [String] = []
    /// What was clicked, until it's done.
    private var pickedAtLogin: Bool?
    @ObservationIgnored private(set) var work: Task<Void, Never>?

    // 4 PHONE
    private(set) var pairing: PairAnswer?
    private(set) var pairError: BackendError?

    private let backend: Backend
    private let program: URL
    private let pause: @Sendable (Duration) async throws -> Void
    /// The server runs: setup is done.
    @ObservationIgnored var onServerRuns: (StatusAnswer) -> Void = { _ in }
    /// "Start when I log in" as it is on this Mac; on before setup is done.
    @ObservationIgnored var atLoginNow: () -> AtLogin = { .on }
    @ObservationIgnored var onAtLogin: (Bool) async -> Void = { _ in }

    static let checkEvery = Duration.seconds(3)
    static let approvalEvery = Duration.seconds(3)
    static let statusEvery = Duration.seconds(1)
    /// How often `status` is asked before a server that doesn't answer is a problem.
    static let statusTries = 10

    init(
        backend: Backend, program: URL, firstTime: Bool,
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.backend = backend
        self.program = program
        self.pause = pause
        step = firstTime ? .welcome : .check
    }

    var isReadOnly: Bool { backend.isReadOnly }
    var isTooOld: Bool { checkError == .tooOld || pairError == .tooOld }

    // MARK: 1 CHECK

    var checkList: CheckList? { check.map { CheckList($0, program: program) } }

    func refreshCheck() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        do {
            check = try await backend.check()
            checkError = nil
        } catch {
            checkError = error
        }
    }

    var canContinue: Bool {
        switch step {
        case .welcome, .phone: true
        case .check: checkError == nil && checkList?.canContinue == true
        case .who: form != nil && !isSaving
        case .turnOn: server == .done
        }
    }

    var canGoBack: Bool {
        switch step {
        case .welcome, .check: false
        case .who: !isSaving
        // Not while a command that changes something runs.
        case .turnOn: share != .working && server != .working
        case .phone: true
        }
    }

    func goOn() {
        guard canContinue else { return }
        switch step {
        case .welcome: step = .check
        case .check: openWho()
        case .who: work = Task { await save() }
        case .turnOn: step = .phone
        case .phone: break
        }
    }

    func goBack() {
        guard canGoBack, let before = SetupStep(rawValue: step.rawValue - 1) else { return }
        if step == .turnOn { work?.cancel() }
        step = before
    }

    // MARK: 2 WHO

    private func openWho() {
        guard let check else { return }
        // What was typed stays after ◀, unless the Mac's account changed meanwhile.
        let account = form?.logins.first(where: \.isThisMac)?.login
        if form == nil || account != check.tailscale?.login { form = WhoForm(check) }
        whoError = nil
        step = .who
    }

    /// Writes the settings. They are step 3's first row; the backend's errors belong to the
    /// fields here, so it happens before that step opens.
    func save() async {
        guard let form, !isSaving else { return }
        isSaving = true
        whoError = nil
        do {
            _ = try await backend.configure(form.settings)
            isSaving = false
            step = .turnOn
            await turnOn()
        } catch {
            isSaving = false
            if case .failed(let code, let message) = error {
                whoError = (WhoForm.field(for: code), message)
            } else {
                whoError = (.other, error.message)
            }
        }
    }

    // MARK: 3 TURN ON

    /// TRY AGAIN: from the row that didn't work.
    func tryAgain() {
        work?.cancel()
        work = Task { if case .problem = share { await turnOn() } else { await startServer() } }
    }

    func useForPocket() {
        guard case .taken = share else { return }
        work = Task { await turnOn(replace: true) }
    }

    /// The rule stays, so the phone can't reach this Mac: step 4 says so. The server runs anyway.
    func leaveIt() {
        guard case .taken = share else { return }
        share = .left
        work = Task { await startServer() }
    }

    func turnOn(replace: Bool = false) async {
        (share, server, warnings) = (.working, .next, [])
        do {
            var answer = try await backend.serve(replace: replace)
            while answer.state == "needs_approval" {
                guard let url = answer.approveUrl.flatMap(URL.init(string:)), url.scheme == "https" else { break }
                share = .waiting(url)
                try await waitForApproval()
                share = .working
                answer = try await backend.serve(replace: replace)
            }
            switch answer.state {
            case "on":
                share = .done
                await startServer()
            case "taken":
                share = .taken(answer.message ?? "Something else uses this Mac's address.")
            default:
                share = .problem(answer.message ?? BackendError.unreadable.message)
            }
        } catch is CancellationError {
            // ◀ or a closed window; the step starts over when it opens again.
        } catch {
            share = .problem((error as? BackendError ?? .unreadable).message)
        }
    }

    /// Until `check` says the tailnet allows it. A check that fails is asked again.
    private func waitForApproval() async throws {
        while true {
            try await pause(Self.approvalEvery)
            try Task.checkCancellation()
            let answer = try? await backend.check()
            try Task.checkCancellation()
            if answer?.tailscale?.serveAllowed == true { return }
        }
    }

    private func startServer() async {
        server = .working
        do {
            let installed = try await backend.serviceInstall(atLogin: atLogin.forInstall)
            warnings = installed.warnings ?? []
            var status = try await backend.status()
            var tries = 0
            // In a read-only run nothing was started, so there's nothing to wait for.
            while status.running != true, !isReadOnly {
                if status.problem == "herdr_not_running" {
                    // The server starts by itself once herdr does, so this goes on looking.
                    server = .problem(status.message ?? BackendError.unreadable.message)
                    tries = 0
                } else {
                    tries += 1
                    if tries >= Self.statusTries || Self.isFinal(status.problem) {
                        server = .problem(status.message ?? BackendError.unreadable.message)
                        return
                    }
                    server = .working
                }
                try await pause(Self.statusEvery)
                try Task.checkCancellation()
                status = try await backend.status()
                try Task.checkCancellation()
            }
            server = .done
            let wanted = atLogin
            onServerRuns(status)
            // For the icon, and for the server when the box changed after the install.
            if let on = wanted.forInstall { await apply(atLogin: on) }
        } catch is CancellationError {
        } catch {
            server = .problem((error as? BackendError ?? .unreadable).message)
        }
    }

    /// Problems that waiting doesn't solve.
    private static func isFinal(_ problem: String?) -> Bool {
        switch problem {
        case "port_busy", "no_config", "config_unreadable": true
        default: false
        }
    }

    var atLogin: AtLogin { pickedAtLogin.map { $0 ? .on : .off } ?? atLoginNow() }

    /// Before the server runs, the tick only says what will happen.
    func setAtLogin(_ on: Bool) {
        pickedAtLogin = on
        if server == .done { Task { await apply(atLogin: on) } }
    }

    /// Afterwards the box shows what this Mac has. A read-only run only keeps the tick.
    private func apply(atLogin on: Bool) async {
        pickedAtLogin = on
        guard !isReadOnly else { return }
        await onAtLogin(on)
        if pickedAtLogin == on { pickedAtLogin = nil }
    }

    // MARK: 4 PHONE

    func refreshPairing() async {
        do {
            pairing = try await backend.pair()
            pairError = nil
        } catch {
            pairError = error
        }
    }

    /// The window closed: stop waiting. A command that is changing something finishes.
    func windowClosed() {
        if canGoBack { work?.cancel() }
    }

    #if DEBUG
    /// Opens on a later step with the form filled in, for screenshots (`Demo`).
    func show(_ step: SetupStep) async {
        await refreshCheck()
        if let check { form = WhoForm(check) }
        self.step = step
        if step == .turnOn { await turnOn() }
        if step == .phone { await refreshPairing() }
    }
    #endif
}
