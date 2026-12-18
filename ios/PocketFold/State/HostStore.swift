import Foundation

/// One paired computer as stored: the host, your rename (`name`, on this phone only), the
/// computer's own name as last seen on `/v0/info` (`infoName`, so it shows while the computer is
/// offline) and the pairing link's name (`linkName`). Never a secret.
struct HostEntry: Equatable, Sendable {
    var config: ServerConfig
    var rename: String? = nil
    var infoName: String? = nil
    var linkName: String? = nil

    var host: String { config.host }

    var stored: [String: String] {
        var d = ["host": config.host]
        if let rename { d["name"] = rename }
        if let infoName { d["infoName"] = infoName }
        if let linkName { d["linkName"] = linkName }
        return d
    }

    init(config: ServerConfig, rename: String? = nil, infoName: String? = nil, linkName: String? = nil) {
        self.config = config
        self.rename = rename
        self.infoName = infoName
        self.linkName = linkName
    }

    init?(stored d: [String: String]) {
        guard let config = d["host"].flatMap(ServerConfig.init(host:)) else { return nil }
        self.init(config: config, rename: d["name"].flatMap(PairingLink.cleanName),
                  infoName: d["infoName"].flatMap(PairingLink.cleanName),
                  linkName: d["linkName"].flatMap(PairingLink.cleanName))
    }
}

/// The paired computers, kept in UserDefaults under `hosts`: a list of `{"host", "name"?,
/// "linkName"?}` entries, in the order they were added. Only hosts and names, never a secret.
///
/// Before there could be several, the app kept one string under `host`. The first launch after
/// the update moves it into the list and deletes the old key, so nobody pairs again.
enum HostStore {
    static let key = "hosts"
    static let legacyKey = "host"

    /// The list, after moving the old single host into it. `override` is the `-host` launch
    /// argument (several separated by commas): it wins for this launch and moves nothing. Renames
    /// stored for those hosts still apply.
    static func load(_ defaults: UserDefaults, override: String? = nil) -> [HostEntry] {
        if let override {
            let stored = storedEntries(defaults)
            return unique(override.split(separator: ",").compactMap { ServerConfig(host: String($0)) }.map { config in
                stored.first { $0.host == config.host } ?? HostEntry(config: config)
            })
        }
        if defaults.array(forKey: key) != nil {
            if defaults.object(forKey: legacyKey) != nil { defaults.removeObject(forKey: legacyKey) }
            return storedEntries(defaults)
        }
        guard let old = defaults.string(forKey: legacyKey) else { return [] }
        let entries = ServerConfig(host: old).map { [HostEntry(config: $0)] } ?? []
        save(entries, defaults)
        defaults.removeObject(forKey: legacyKey)
        return entries
    }

    static func save(_ entries: [HostEntry], _ defaults: UserDefaults) {
        defaults.set(entries.map(\.stored), forKey: key)
    }

    private static func storedEntries(_ defaults: UserDefaults) -> [HostEntry] {
        unique(((defaults.array(forKey: key) as? [[String: String]]) ?? []).compactMap(HostEntry.init(stored:)))
    }

    /// One entry per host, the first one kept.
    private static func unique(_ entries: [HostEntry]) -> [HostEntry] {
        var seen: Set<String> = []
        return entries.filter { seen.insert($0.host).inserted }
    }

    /// `-host 127.0.0.1:8743` on the command line, from the argument domain only, so it never
    /// counts as a stored host. Debug builds only: a Release build reads no launch arguments.
    static var launchOverride: String? {
        #if DEBUG
        UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[legacyKey] as? String
        #else
        nil
        #endif
    }
}
