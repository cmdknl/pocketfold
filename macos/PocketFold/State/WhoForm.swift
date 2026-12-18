import Foundation

/// Step 2's fields: prefilled from `check --json`, turned into what `configure` writes.
struct WhoForm: Equatable {
    struct Login: Equatable, Identifiable {
        var login: String
        var isThisMac: Bool
        var allowed: Bool
        var id: String { login }
    }
    struct Folder: Equatable, Identifiable {
        var path: String
        var display: String
        var ago: String?
        var ticked: Bool
        /// The key a folder already has in the config. It stays, since the phone knows it by that.
        var key: String?
        var id: String { path }
    }
    enum Field { case logins, name, folders, other }

    static let foldersShown = 10

    var logins: [Login]
    var name: String
    var folders: [Folder]
    private var claudeConfigDir: String?

    init(_ check: CheckAnswer, now: Date = .now) {
        let mine = check.tailscale?.login
        let configured = check.config?.allowedLogins ?? []
        var all = configured.map { Login(login: $0, isThisMac: $0 == mine, allowed: true) }
        if let mine, !configured.contains(mine) {
            // Offered, and ticked unless the config already says who may.
            all.insert(Login(login: mine, isThisMac: true, allowed: configured.isEmpty), at: 0)
        }
        logins = all
        name = check.config?.name ?? check.suggestedName ?? ""

        let projects = check.config?.projects ?? []
        let key = { (path: String) in projects.first { $0.path == path }?.key }
        let offered = check.folders ?? []
        let isTicked = { (path: String) in projects.contains { $0.path == path } }
        folders = offered.prefix(Self.foldersShown).map {
            Folder(
                path: $0.path, display: $0.display ?? Self.tilde($0.path), ago: Self.ago($0, now: now),
                ticked: isTicked($0.path), key: key($0.path))
        }
        // A folder of the config that isn't among those must stay in it.
        for project in projects where !folders.contains(where: { $0.path == project.path }) {
            let known = offered.first { $0.path == project.path }
            folders.append(
                Folder(
                    path: project.path, display: known?.display ?? Self.tilde(project.path),
                    ago: known.flatMap { Self.ago($0, now: now) }, ticked: true, key: project.key))
        }
        // A service doesn't see $CLAUDE_CONFIG_DIR, so it is saved.
        claudeConfigDir = check.claude?.fromEnv == true ? check.claude?.dir : nil
    }

    var settings: ConfigureSettings {
        let name = name.trimmingCharacters(in: .whitespaces)
        return ConfigureSettings(
            allowedLogins: logins.filter(\.allowed).map(\.login),
            name: name.isEmpty ? nil : name,
            projects: folders.filter(\.ticked).map { .init(key: $0.key, path: $0.path) },
            claudeConfigDir: claudeConfigDir)
    }

    /// The backend checks the account; here only an empty or known one is dropped.
    mutating func addLogin(_ typed: String) {
        let login = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !login.isEmpty else { return }
        if let i = logins.firstIndex(where: { $0.login == login }) {
            logins[i].allowed = true
        } else {
            logins.append(Login(login: login, isThisMac: false, allowed: true))
        }
    }

    mutating func addFolder(_ url: URL) {
        let path = url.path(percentEncoded: false)
        let clean = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        if let i = folders.firstIndex(where: { $0.path == clean }) {
            folders[i].ticked = true
        } else {
            folders.append(Folder(path: clean, display: Self.tilde(clean), ticked: true))
        }
    }

    /// The field an error of `configure` belongs to.
    static func field(for code: String) -> Field {
        switch code {
        case "no_logins", "bad_login": .logins
        case "bad_name": .name
        case "bad_project": .folders
        default: .other
        }
    }

    private static func tilde(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let prefix = home.hasSuffix("/") ? home : home + "/"
        return path.hasPrefix(prefix) ? "~/" + path.dropFirst(prefix.count) : path
    }

    /// `2h ago`, `yesterday`, `4d ago`; the backend's words for an older or unreadable time.
    static func ago(_ folder: CheckAnswer.Folder, now: Date) -> String? {
        guard let text = folder.lastUsed, let date = try? Date(text, strategy: .iso8601) else { return folder.ago }
        let minutes = Int(now.timeIntervalSince(date) / 60)
        return switch minutes {
        case ..<1: "now"
        case ..<60: "\(minutes)m ago"
        case ..<(24 * 60): "\(minutes / 60)h ago"
        case ..<(48 * 60): "yesterday"
        case ..<(14 * 24 * 60): "\(minutes / (24 * 60))d ago"
        default: folder.ago ?? "\(minutes / (24 * 60))d ago"
        }
    }
}
