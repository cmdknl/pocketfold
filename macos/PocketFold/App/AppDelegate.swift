import AppKit
import SwiftUI

/// An agent app: the menu bar item is always there, and the Dock icon only while a window is.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var model: AppModel?
    private var statusItem: StatusItem?
    private var setup: SetupModel?
    private var setupWindow: NSWindow?
    private var pairingWindow: NSWindow?
    private var moveWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The unit tests run inside the app; it must not look at this Mac then, let alone act.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        Fonts.register()
        NSApp.mainMenu = makeMainMenu()

        #if DEBUG
        if UserDefaults.standard.string(forKey: "demoStep") == "move" { return openMoveFirst() }
        if let demo = Demo(UserDefaults.standard) {
            start(demo.model)
            demo.open(in: self)
            return
        }
        #endif
        let program = ProcessRunner.bundledProgram
        #if DEBUG
        let readOnly = UserDefaults.standard.bool(forKey: "readOnly")
        let runner: any ProgramRunner = readOnly ? ReadOnlyRunner(program: program) : ProcessRunner(program: program)
        #else
        // Debug builds run from Xcode's build folder, wherever that is.
        if Place.mustMove(
            program: program, setupProgram: DefaultsStore().setupProgram,
            home: FileManager.default.homeDirectoryForCurrentUser)
        {
            return openMoveFirst()
        }
        let readOnly = false
        let runner = ProcessRunner(program: program)
        #endif
        let model = AppModel(
            backend: Backend(runner: runner, isReadOnly: readOnly), program: program,
            store: readOnly ? MemoryStore(setupDone: DefaultsStore().setupDone) : DefaultsStore(),
            loginItem: readOnly ? MemoryLoginItem(isOn: SystemLoginItem().isOn) : SystemLoginItem())
        start(model)
        Task { await model.poll() }
        #if DEBUG
        if readOnly, UserDefaults.standard.bool(forKey: "demoOpenMenu") {
            Task {
                try? await Task.sleep(for: .seconds(1))
                openMenu()
            }
            return
        }
        if readOnly, let step = Demo.step(UserDefaults.standard.string(forKey: "openStep")) {
            let setup = model.makeSetup()
            openSetup(setup: setup)
            Task { await setup.show(step) }
            return
        }
        #endif
        if !model.setupDone { openSetup() }
    }

    private func start(_ model: AppModel) {
        self.model = model
        model.notify = { title, text in
            // From the run loop, not from the task that calls this: the alert would hold up every
            // other task, the one that quits included. It can be up with nobody there, so it
            // mustn't hold up a quit or a logout either.
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    let alert = NSAlert()
                    alert.messageText = title
                    alert.informativeText = text
                    alert.window.preventsApplicationTerminationWhenModal = false
                    NSApp.activate()
                    alert.runModal()
                }
            }
        }
        statusItem = StatusItem(model: model) { [weak self] in self?.perform($0) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if let moveWindow { bringUp(moveWindow) } else if !hasVisibleWindows, model != nil { openSetup() }
        return false
    }

    // MARK: The menu

    func perform(_ action: MenuContent.Action) {
        guard let model else { return }
        switch action {
        case .setUp, .settings: openSetup()
        case .turnOn: Task { await model.turnOn() }
        case .turnOff: Task { await model.turnOff() }
        case .tryAgain: Task { await model.tryAgain() }
        case .pairingCode: openPairing()
        case .startAtLogin: Task { await model.setAtLogin(model.atLogin != .on) }
        case .openLog:
            Task {
                if let log = await model.logFile(), FileManager.default.fileExists(atPath: log.path) {
                    Opener.open(log)
                } else {
                    model.notify("There's no log yet", "The server writes it when it runs.")
                }
            }
        case .quit: NSApp.terminate(nil)
        }
    }

    /// Every quit comes through here: the menu's, ⌘Q and the Dock's. It stops the server first.
    /// Not when the session ends: the server is back at the next login.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Without a model this is the MOVE POCKET FIRST screen, which only quits.
        guard let model, !SessionEnd.isReason(for: NSAppleEventManager.shared().currentAppleEvent) else {
            return .terminateNow
        }
        Task {
            await model.stopForQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    #if DEBUG
    func openMenu() { statusItem?.openMenu() }
    #endif

    // MARK: Windows

    func openSetup() {
        guard let model else { return }
        openSetup(setup: setupWindow?.isVisible == true ? setup ?? model.makeSetup() : continued() ?? model.makeSetup())
    }

    /// A setup whose window closed while a command still ran goes on where it was.
    private func continued() -> SetupModel? {
        guard let setup, setup.step == .turnOn, !setup.canGoBack else { return nil }
        return setup
    }

    func openSetup(setup: SetupModel) {
        self.setup = setup
        let window = setupWindow ?? makeWindow(title: "Pocket for Mac", autosave: "setup")
        setupWindow = window
        show(window, content: SetupHost(model: setup) { [weak window] in window?.close() })
    }

    /// Nothing else exists then: no model, no menu bar item. So quitting here only quits. It never
    /// stops a server that another copy of Pocket runs.
    private func openMoveFirst() {
        let window = makeWindow(title: "Pocket for Mac", autosave: "move")
        moveWindow = window
        show(window, content: MoveFirstView { NSApp.terminate(nil) })
    }

    func openPairing() {
        guard let model else { return }
        let window = pairingWindow ?? makeWindow(title: "Pairing code", autosave: "pairing")
        pairingWindow = window
        if !window.isVisible { show(window, content: PairingView(backend: model.backend)) } else { bringUp(window) }
    }

    private func makeWindow(title: String, autosave: String) -> NSWindow {
        let window = NSWindow(
            contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: true)
        window.title = title
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        // These windows' own header says it.
        if autosave != "pairing" { window.titleVisibility = .hidden }
        window.backgroundColor = NSColor(Palette().bg)
        window.delegate = self
        window.identifier = NSUserInterfaceItemIdentifier(autosave)
        return window
    }

    private func show(_ window: NSWindow, content: some View) {
        let isNew = window.frameAutosaveName.isEmpty
        let host = NSHostingController(rootView: content)
        host.sizingOptions = .preferredContentSize
        window.contentViewController = host
        if isNew {
            window.setContentSize(host.view.fittingSize)
            window.center()
            if let name = window.identifier?.rawValue { window.setFrameAutosaveName(name) }
        }
        bringUp(window)
    }

    private func bringUp(_ window: NSWindow) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        // Without its window there's nothing left to quit it with.
        if window === moveWindow { return NSApp.terminate(nil) }
        if window === setupWindow { setup?.windowClosed() }
        window.contentViewController = nil
        if ![setupWindow, pairingWindow].contains(where: { $0 !== window && $0?.isVisible == true }) {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    /// Shown while a window is open; the text fields need Edit for copy and paste.
    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let menu = NSMenu(title: title)
            menu.items = items
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        func item(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
            NSMenuItem(title: title, action: action, keyEquivalent: key)
        }
        // The app menu, whose title macOS takes from the bundle: the full name, like the Dock's.
        add("Pocket Fold", [
            item("About Pocket Fold", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""), .separator(),
            item("Hide Pocket Fold", #selector(NSApplication.hide(_:)), "h"), .separator(),
            item("Quit Pocket Fold", #selector(NSApplication.terminate(_:)), "q"),
        ])
        add("Edit", [
            item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "Z"), .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        add("Window", [
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        return main
    }
}

/// Follows whether the window is in front, for the steps that look again by themselves.
private struct SetupHost: View {
    @Environment(\.controlActiveState) private var active
    let model: SetupModel
    let close: () -> Void

    var body: some View {
        SetupView(model: model, isKey: active == .key, close: close)
    }
}
