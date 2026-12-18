/// What starts when the user logs in: the one switch "Start when I log in" over two things, the
/// menu bar icon (the login item) and the server (the service's own setting).
enum AtLogin: Equatable {
    case on, off
    /// The service starts, without the icon.
    case serverOnly

    /// - Parameters:
    ///   - icon: macOS opens Pocket at login. That's enough for on: Pocket starts the server when it opens.
    ///   - server: the service starts at login; `nil` when there is none, or nobody looked yet.
    init(icon: Bool, server: Bool?) { self = icon ? .on : server == true ? .serverOnly : .off }

    var label: String { self == .serverOnly ? "Start when I log in (server only)" : "Start when I log in" }

    /// What `service install --at-login` is told; `nil` leaves it as it is.
    var forInstall: Bool? {
        switch self {
        case .on: true
        case .off: false
        case .serverOnly: nil
        }
    }
}

extension StatusAnswer {
    /// Before 0.2.5 the answer doesn't say, and a service always starts at login.
    var serverAtLogin: Bool? { startsAtLogin ?? (serviceInstalled == true ? true : nil) }
}
