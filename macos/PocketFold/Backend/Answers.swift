import Foundation

// The JSON of docs/cli-json.md. Every field is optional: some are null by design, and a missing
// one must not make the whole answer unreadable.

struct ErrorAnswer: Decodable {
    var error: String?
    var message: String?
}

enum ItemState: Equatable, Decodable, Sendable {
    case ok, missing, needsYou
    case other(String)

    init(from decoder: any Decoder) throws {
        switch try decoder.singleValueContainer().decode(String.self) {
        case "ok": self = .ok
        case "missing": self = .missing
        case "needs_you": self = .needsYou
        case let word: self = .other(word)
        }
    }
}

struct CheckAnswer: Decodable, Equatable, Sendable {
    struct Herdr: Decodable, Equatable, Sendable {
        var state: ItemState?
        var message: String?
        var notes: [String]?
        var running: Bool?
        var claudeIntegration: Bool?
    }
    struct Claude: Decodable, Equatable, Sendable {
        var state: ItemState?
        var message: String?
        var dir: String?
        var fromEnv: Bool?
    }
    struct Tailscale: Decodable, Equatable, Sendable {
        var state: ItemState?
        var message: String?
        var notes: [String]?
        /// The codes of what's in the way, most important first: `message` is the first one's
        /// sentence, `notes` has the others' in the same order.
        var problems: [String]?
        var cli: String?
        var login: String?
        var host: String?
        var serveAllowed: Bool?
    }
    struct Serve: Decodable, Equatable, Sendable {
        var state: ItemState?
        var message: String?
        var target: String?
        var ours: Bool?
    }
    struct Service: Decodable, Equatable, Sendable {
        var installed: Bool?
        var running: Bool?
        var problem: String?
        var log: String?
        var serviceExe: String?
        var exe: String?
    }
    struct Folder: Decodable, Equatable, Sendable {
        var path: String
        var display: String?
        var lastUsed: String?
        var ago: String?
        var inConfig: Bool?
    }

    var version: String?
    var herdr: Herdr?
    var claude: Claude?
    var tailscale: Tailscale?
    var serve: Serve?
    var service: Service?
    var config: ConfigAnswer?
    var folders: [Folder]?
    var suggestedName: String?
}

struct ConfigAnswer: Decodable, Equatable, Sendable {
    struct Project: Codable, Equatable, Sendable {
        var key: String?
        var path: String
    }
    var exists: Bool?
    var readable: Bool?
    var error: String?
    var allowedLogins: [String]?
    var name: String?
    var projects: [Project]?
}

struct ConfigureAnswer: Decodable, Equatable, Sendable {
    var written: Bool?
    var restarted: Bool?
    var message: String?
    var config: ConfigAnswer?
}

struct ServeAnswer: Decodable, Equatable, Sendable {
    var state: String?
    var host: String?
    var message: String?
    var approveUrl: String?
    var current: String?
}

struct ServiceInstallAnswer: Decodable, Equatable, Sendable {
    var changed: Bool?
    var running: Bool?
    var log: String?
    var exe: String?
    var warnings: [String]?
    var message: String?
}

struct AtLoginAnswer: Decodable, Equatable, Sendable {
    var startsAtLogin: Bool?
    var changed: Bool?
    var running: Bool?
    var message: String?
}

/// `status`, and what `start`, `stop` and `restart` answer (those add `ok` and `result`).
struct StatusAnswer: Decodable, Equatable, Sendable {
    /// This Mac's name in the app, from the config.
    var name: String?
    var state: String?
    var message: String?
    var problem: String?
    var running: Bool?
    var startedBy: String?
    var serviceInstalled: Bool?
    /// `nil` without a service, and from a backend before 0.2.5.
    var startsAtLogin: Bool?
    var version: String?
    var runningVersion: String?
    var host: String?
    var serve: String?
    var sessions: Int?
    var ok: Bool?
    var result: String?
}

struct PairAnswer: Decodable, Equatable, Sendable {
    struct Warning: Decodable, Equatable, Sendable {
        var code: String?
        var message: String?
    }
    var link: String?
    var host: String?
    var name: String?
    var warnings: [Warning]?
}

/// What `configure --stdin` reads. A `nil` folder stays as it is; a `nil` name is written as
/// `null`, which removes it.
struct ConfigureSettings: Encodable, Equatable, Sendable {
    var allowedLogins: [String]
    var name: String?
    var projects: [ConfigAnswer.Project]
    var claudeConfigDir: String?

    private enum CodingKeys: String, CodingKey {
        case allowedLogins = "allowed_logins", name, projects, claudeConfigDir = "claude_config_dir"
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(allowedLogins, forKey: .allowedLogins)
        try c.encode(name, forKey: .name)
        try c.encode(projects, forKey: .projects)
        try c.encodeIfPresent(claudeConfigDir, forKey: .claudeConfigDir)
    }
}
