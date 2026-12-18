#if DEBUG
import Foundation

/// Opens a setup step or a menu state with canned data (macos/README.md): `-demoStep check
/// -demoCase notSignedIn`, or `-demoMenu stopped`. Runs no program and changes nothing.
@MainActor
struct Demo {
    let model: AppModel
    private let step: SetupStep?
    private let opensMenu: Bool
    private let starts: Bool
    private let opensPairing: Bool
    private let hasCase: Bool

    init?(_ arguments: UserDefaults) {
        let stepName = arguments.string(forKey: "demoStep")
        let menuName = arguments.string(forKey: "demoMenu")
        guard stepName != nil || menuName != nil else { return nil }
        step = Self.step(stepName)
        if let stepName, step == nil, stepName != "pairing" { NSLog("No demo step %@", stepName) }
        opensPairing = stepName == "pairing"
        hasCase = arguments.string(forKey: "demoCase") != nil
        opensMenu = menuName != nil && arguments.bool(forKey: "demoOpenMenu")

        starts = menuName == "starting"

        let serverOnly = [menuName, arguments.string(forKey: "demoCase")].contains("serverOnly")
        var answers = Canned.allWell
        for (key, value) in Self.answers(stepName, arguments.string(forKey: "demoCase")) { answers[key] = value }
        switch menuName {
        case "stopped": answers["status"] = [.ok(Canned.statusStopped)]
        case "starting": (answers["status"], answers["start"]) = ([.ok(Canned.statusStopped)], [.hanging])
        case "needsYou": answers["status"] = [.ok(Canned.herdrOffStatus)]
        case "tooOld": answers["status"] = [.usage]
        default: break
        }
        model = AppModel(
            backend: Backend(runner: StandIn(answers)), program: Canned.program,
            store: MemoryStore(setupDone: menuName != nil && menuName != "setUp" || serverOnly),
            loginItem: MemoryLoginItem(isOn: menuName != nil && !serverOnly))
    }

    static func step(_ name: String?) -> SetupStep? {
        let steps: [String: SetupStep] = [
            "welcome": .welcome, "check": .check, "who": .who, "turnOn": .turnOn, "phone": .phone,
        ]
        return name.flatMap { steps[$0] }
    }

    private static func down(_ code: String, _ sentence: String) -> [String: [StandIn.Answer]] {
        ["check": [.ok(Canned.check(tailscale: Canned.tailscaleDown(code, sentence)))]]
    }

    private static let badName = StandIn.Answer.no(
        "bad_name", "The name must be 1 to 32 characters, without line breaks or tabs.")

    private static func answers(_ step: String?, _ demoCase: String?) -> [String: [StandIn.Answer]] {
        switch (step, demoCase) {
        case ("check", "notSignedIn"): ["check": [.ok(Canned.check(tailscale: Canned.tailscaleOff))]]
        case ("check", "notConnected"): down("switched_off", "Tailscale is signed in but switched off.")
        case ("check", "notRunning"): down("not_running", "Tailscale isn't running.")
        case ("check", "starting"): down("starting", "Tailscale is still connecting; try again in a moment.")
        case ("check", "needsApproval"): down("needs_machine_approval", Canned.approvalSentence)
        case ("check", "unknown"): down("unknown", "`tailscale status` didn't run.")
        case ("check", "nothing"):
            ["check": [.ok(Canned.check(herdr: Canned.herdrMissing, claude: Canned.claudeMissing, tailscale: Canned.tailscaleMissing))]]
        case ("check", "herdrOff"): ["check": [.ok(Canned.check(herdr: Canned.herdrOff))]]
        case ("check", "httpsOff"):
            ["check": [.ok(Canned.check(tailscale: Canned.tailscale([Canned.httpsOff])))]]
        case ("check", "tagged"):
            ["check": [.ok(Canned.check(tailscale: Canned.tailscale([Canned.tagged], login: nil)))]]
        case ("check", "earlier"): ["check": [.ok(Canned.check(service: Canned.earlierService))]]
        case ("check", "tooOld"): ["check": [.usage]]
        case ("who", "badName"):
            ["configure": [badName]]
        case ("who", "full"):
            ["check": [.ok(Canned.check(config: Canned.twoAccounts, moreFolders: 9))], "configure": [badName]]
        case ("turnOn", "working"): ["serve": [.hanging]]
        case ("turnOn", "approval"):
            ["serve": [.ok(Canned.serveApproval)], "check": [.ok(Canned.check(tailscale: Canned.tailscale(serveAllowed: false)))]]
        case ("turnOn", "taken"): ["serve": [.ok(Canned.serveTaken)]]
        case ("turnOn", "portBusy"): ["service install": [Canned.portBusy]]
        case ("turnOn", "herdrOff"): ["status": [.ok(Canned.herdrOffStatus)]]
        case ("phone", "warning"), ("pairing", "warning"): ["pair": [.ok(Canned.pairWarnings)]]
        case ("phone", "notReady"), ("pairing", "notReady"):
            ["pair": [.no("tailscale_not_ready", "Tailscale isn't connected. So there's no host to pair with.")]]
        default: [:]
        }
    }

    func open(in app: AppDelegate) {
        if let step {
            let setup = model.makeSetup()
            app.openSetup(setup: setup)
            Task {
                if step != .welcome { await setup.show(step) }
                // The cases of step 2 are about what CONTINUE answers.
                if step == .who, hasCase { await setup.save() }
            }
        }
        if opensPairing { app.openPairing() }
        Task {
            await model.refresh()
            if starts { Task { await model.turnOn() } }
            if opensMenu {
                try? await Task.sleep(for: .seconds(1))
                app.openMenu()
            }
        }
    }
}
#endif
