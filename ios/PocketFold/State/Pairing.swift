import Foundation

/// The pairing link `pocketfold://add?host=<host>` that `pocketfold setup` and `pair` show as a
/// QR code (docs/design.md, "Pairing link"). A link can come from anywhere, so the app only ever
/// offers to add the host after asking (`PairingSheet`); this file just reads it.
enum PairingLink {
    static let scheme = "pocketfold"

    enum Problem: Error, Equatable, Sendable {
        /// Another scheme, or `pocketfold://` something other than `add`.
        case notPairingLink
        case missingHost
        case badHost(String)
        /// 127.0.0.1 or localhost: plain http, so only Debug builds take it from a link.
        case loopback(String)

        var message: String {
            switch self {
            case .notPairingLink: "This isn't a Pocket pairing link."
            case .missingHost: "The link doesn't say which computer to add."
            case .badHost(let host): "\u{201C}\(host)\u{201D} isn't a host name."
            case .loopback: "A link can't add this device's own address."
            }
        }
    }

    /// Debug builds accept loopback hosts from a link, for the local demo backend.
    static var allowsLoopback: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    /// The host a pairing link asks to add. Only the `host` query item counts (percent-decoded);
    /// every other query item is ignored, so later versions can add some. The host goes through
    /// the same check as the typed field, and may hold only letters, digits, `.`, `-` and a `:port`.
    static func config(from url: URL, allowLoopback: Bool = allowsLoopback) -> Result<ServerConfig, Problem> {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == scheme
        else { return .failure(.notPairingLink) }
        // `pocketfold://add?…` has host "add"; also take `pocketfold:add` and `pocketfold:///add`.
        let target = (parts.host ?? "").isEmpty ? parts.path : (parts.host ?? "") + parts.path
        guard target.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "add" else {
            return .failure(.notPairingLink)
        }
        guard let raw = parts.queryItems?.first(where: { $0.name == "host" })?.value else {
            return .failure(.missingHost)
        }
        let host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return .failure(.missingHost) }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-:")
        guard host.unicodeScalars.allSatisfy(allowed.contains), let config = ServerConfig(host: host) else {
            return .failure(.badHost(host))
        }
        if config.isLocal && !allowLoopback { return .failure(.loopback(config.host)) }
        return .success(config)
    }

    /// The link's `name` item (`pocketfold://add?host=…&name=linuxbox`, from backend 0.1.3), used
    /// until the computer's own `/v0/info` answers. Plain text only: control characters are
    /// dropped, whitespace is squeezed, and it is cut at 32 characters. Nil when empty or missing.
    static func name(from url: URL) -> String? {
        guard let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "name" })?.value
        else { return nil }
        return cleanName(raw)
    }

    /// A name for display: no control characters, single spaces, at most 32 characters.
    static func cleanName(_ raw: String) -> String? {
        let printable = String(String.UnicodeScalarView(raw.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.illegalCharacters.contains($0)
        }))
        let words = printable.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let name = String(words.prefix(32)).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
}

/// The pairing sheet's question: "Add mybox?" with no computer yet, "Add mybox next to linuxbox?"
/// with one, "Add mybox next to your other computers?" with two or more.
enum PairingText {
    static func question(_ name: String, others: [String]) -> String {
        switch others.count {
        case 0: "Add \(name)?"
        case 1: "Add \(name) next to \(others[0])?"
        default: "Add \(name) next to your other computers?"
        }
    }
}

/// What a pairing link (or a scanned code) asks the user to confirm.
enum Pairing: Identifiable, Equatable, Sendable {
    /// The computer, and the link's `name` if it had one.
    case add(ServerConfig, name: String?)
    case problem(PairingLink.Problem)

    var id: String {
        switch self {
        case .add(let config, _): "add:\(config.host)"
        case .problem(let problem): "problem:\(problem.message)"
        }
    }
}
