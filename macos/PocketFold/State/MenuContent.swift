import Foundation

/// What the menu bar shows: the icon and the menu's lines, from `status --json`.
struct MenuContent: Equatable {
    enum Icon: Equatable { case awake, asleep, alert }
    enum Action: Equatable {
        case setUp, turnOn, turnOff, tryAgain, pairingCode, startAtLogin, settings, openLog, quit
    }
    enum Tick: Equatable { case none, on, mixed }
    enum Entry: Equatable {
        case title(String)
        case detail(String)
        case separator
        case item(Action, String, tick: Tick = .none, enabled: Bool = true)
    }

    var icon: Icon
    var entries: [Entry]

    /// - Parameters:
    ///   - status: the last answer, or `nil` before the first one.
    ///   - error: why the last `status` gave no answer.
    ///   - busy: the server is being turned on or off.
    ///   - starting: it is being turned on, by Turn on or because Pocket opened.
    init(
        setupDone: Bool, status: StatusAnswer?, error: BackendError? = nil,
        atLogin: AtLogin = .off, busy: Bool = false, starting: Bool = false
    ) {
        let quit = [Entry.separator, .item(.quit, "Quit Pocket")]
        if error == .tooOld {
            icon = .alert
            entries = [.title(BackendError.tooOldMessage)] + quit
            return
        }
        icon = Self.icon(status, error: error)
        guard setupDone else {
            entries = [.item(.setUp, "Set up this Mac…")] + quit
            return
        }

        let on = Entry.item(.turnOn, "Turn on", enabled: !busy)
        let off = Entry.item(.turnOff, "Turn off", enabled: !busy)
        let again = Entry.item(.tryAgain, "Try again", enabled: !busy)
        let title: String, detail: String?, power: [Entry]
        switch (status?.state, error) {
        case (_, let error?):
            (title, detail, power) = ("Something went wrong", error.message, [again, off])
        case (nil, _):
            (title, detail, power) = ("Pocket", "Looking at the server…", [])
        case ("ok", _):
            (title, detail, power) = ("Pocket is on", Self.summary(status), [off])
        case ("stopped", _) where starting:
            (title, detail, power) = ("Pocket is starting", "Your phone can connect in a moment.", [on])
        case ("stopped", _):
            (title, detail, power) = ("Pocket is off", "Your phone can't reach this Mac until you turn it on.", [on])
        default:
            (title, detail) = Self.problem(status)
            power = [again, off]
        }
        let tick: Tick = switch atLogin {
        case .on: .on
        case .off: .none
        case .serverOnly: .mixed
        }
        entries = [.title(title)] + [detail.map(Entry.detail)].compactMap(\.self) + [.separator] + power
            + [
                .item(.pairingCode, "Pairing code…"),
                // Not while the server is being started, or before it's known what it does at login.
                .item(.startAtLogin, atLogin.label, tick: tick, enabled: !busy && status != nil),
                .item(.settings, "Settings…"),
                .item(.openLog, "Open log"),
            ] + quit
    }

    private static func icon(_ status: StatusAnswer?, error: BackendError?) -> Icon {
        if error != nil { return .alert }
        return switch status?.state {
        case "ok": .awake
        case "stopped", nil: .asleep
        default: .alert
        }
    }

    private static func summary(_ status: StatusAnswer?) -> String? {
        let name = status?.name ?? status?.host?.split(separator: ".").first.map(String.init)
        let sessions = status?.sessions.map { $0 == 1 ? "1 Claude Code session" : "\($0) Claude Code sessions" }
        let parts = [name, sessions].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func problem(_ status: StatusAnswer?) -> (String, String?) {
        switch status?.problem {
        case "herdr_not_running": ("herdr isn't running", "Start herdr and Pocket picks it up by itself.")
        case "port_busy": ("Another program is in the way", status?.message)
        case "no_config": ("Pocket isn't set up", status?.message)
        case "config_unreadable": ("The settings can't be read", status?.message)
        default: ("The server doesn't answer", status?.message)
        }
    }
}
