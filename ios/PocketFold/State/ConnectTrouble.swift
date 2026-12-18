import Foundation

/// The program on the computer and where it comes from (docs/design.md section 17). One place
/// each, so a public address or a new name is a one-line change.
enum PocketInstall {
    /// The command the guide tells people to type.
    static let command = "pocketfold"
    /// What step 2's LINUX tab copies: the install script in the public repository. One constant,
    /// so a domain in front of it later is a one-line change.
    static let line = "curl -fsSL https://raw.githubusercontent.com/cmdknl/pocketfold/main/install.sh | sh"
    /// What step 2's MAC tab copies: the latest Pocket for Mac release. One constant, like `line`.
    static let macDownload = "https://github.com/cmdknl/pocketfold/releases/latest/download/PocketFold.dmg"
}

/// "It doesn't connect" (docs/design.md section 17, screen 5): which part of the way from the
/// phone to the backend failed, as far as the app can tell from the error, with the checks to
/// make in order. Which error means which case is an assumption until tried on a real phone.
enum ConnectTrouble: String, CaseIterable, Equatable, Sendable {
    /// The name didn't resolve: usually Tailscale is off on the phone, or the host is wrong.
    case notFound
    /// No answer in time: the computer is off or asleep, or Tailscale is off there.
    case noAnswer
    /// The computer is there but nothing listens: `tailscale serve` isn't set up yet.
    case refused
    /// TLS failed: HTTPS certificates are off in the tailnet.
    case insecure
    /// `tailscale serve` answered 502 itself: the backend behind it isn't running.
    case backendDown
    /// 403: this Tailscale login isn't allowed.
    case forbidden
    /// An answer, but not the backend's: another server, or a much older backend.
    case somethingElse

    /// The one mapping from what the app saw to a case. Nil keeps today's text ("Can't reach …",
    /// both checks), for errors that don't point at one part.
    static func diagnose(_ error: PocketError) -> ConnectTrouble? {
        switch error {
        case .unreachable(let code?):
            switch code {
            case .cannotFindHost, .dnsLookupFailed:
                return .notFound
            case .timedOut:
                return .noAnswer
            case .cannotConnectToHost:
                return .refused
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
                 .clientCertificateRejected, .clientCertificateRequired:
                return .insecure
            default:
                return nil
            }
        case .unreachable(nil):
            return nil
        case .forbidden:
            return .forbidden
        // The backend's own errors carry a JSON code (its own 502 is `upstream`, herdr not
        // answering); `http_…` means the body wasn't the backend's.
        case .server(502, "http_502"):
            return .backendDown
        case .server(_, let code) where code.hasPrefix("http_"):
            return .somethingElse
        case .badResponse:
            return .somethingElse
        case .server, .wrongHost:
            return nil
        }
    }

    /// The chain in WHERE IT STOPS: PHONE · TAILSCALE · MYBOX · BACKEND.
    enum Part: Int, CaseIterable, Sendable {
        case phone, tailscale, computer, backend
    }

    /// The part the × goes before; it and the parts after it are muted.
    var stopsBefore: Part {
        switch self {
        case .notFound: .tailscale
        case .noAnswer, .refused, .insecure: .computer
        case .backendDown, .forbidden, .somethingElse: .backend
        }
    }

    func title(_ name: String) -> String {
        switch self {
        case .notFound: "This phone can't find \(name)."
        case .noAnswer: "\(name) doesn't answer."
        case .refused: "\(name) is there, but setup isn't finished."
        case .insecure: "\(name) can't make a secure connection yet."
        case .backendDown: "Tailscale works, but the backend isn't running."
        case .forbidden: "\(name) doesn't allow this Tailscale login."
        case .somethingElse: "Something else answers at this address."
        }
    }

    /// One numbered line of CHECK, IN THIS ORDER: the words, then a command or host in mono, and
    /// a link where it helps.
    struct Check: Equatable, Sendable {
        var text: String
        var mono: String? = nil
        var link: CheckLink? = nil
    }

    enum CheckLink: Equatable, Sendable {
        /// "Open Tailscale ↗": the App Store page, which offers OPEN when it's installed.
        case tailscale
        /// Tailscale's admin console, where HTTPS certificates are turned on.
        case adminConsole
    }

    func checks(host: String) -> [Check] {
        let command = PocketInstall.command
        switch self {
        case .notFound:
            return [
                Check(text: "Is Tailscale on, on this phone?", link: .tailscale),
                Check(text: "Is it signed in with the same account as the computer?"),
                Check(text: "Is the host right?", mono: host),
            ]
        case .noAnswer:
            return [
                Check(text: "Is the computer on and awake?"),
                Check(text: "Is Tailscale on there?"),
            ]
        // Each line that names a command says first what a Mac with Pocket for Mac does
        // (its menu: docs/mac-app.md), then the terminal's command.
        case .refused:
            return [Check(text: "On a Mac, open Pocket and finish its setup. In a terminal:",
                          mono: "\(command) setup")]
        case .insecure:
            return [Check(text: "Turn on HTTPS certificates in Tailscale's admin console. Then run setup again on the computer.",
                          link: .adminConsole)]
        case .backendDown:
            return [Check(text: "On a Mac, click the sheep in the menu bar: it says what's wrong. In a terminal:",
                          mono: "\(command) status")]
        case .forbidden:
            return [Check(text: "This phone is signed in to Tailscale with another account than setup allowed. Add it. On a Mac: \u{201C}Settings\u{2026}\u{201D} under the sheep in the menu bar. In a terminal:",
                          mono: "\(command) setup")]
        case .somethingElse:
            return [
                Check(text: "Is the host right?", mono: host),
                Check(text: "Update the server. On a Mac: get Pocket for Mac again. In a terminal:",
                      mono: "\(command) update"),
            ]
        }
    }
}
