import Foundation

/// Step 1's rows and what blocks CONTINUE, from `check --json`.
struct CheckList: Equatable {
    enum Mark: String { case ok = "✓", needsYou = "!", later = "·" }
    enum Detail: Equatable { case plain(String), badge(String) }
    enum Action: Equatable {
        case link(title: String, url: URL)
        case openTailscale
        case adminConsole
    }
    struct Row: Equatable, Identifiable {
        var name: String
        var mark: Mark
        var detail: Detail
        var sentences: [String] = []
        var action: Action?
        var id: String { name }
    }

    var rows: [Row]
    var canContinue: Bool
    /// The service runs another program than the one in this app: an older terminal install.
    var hasEarlierInstall: Bool

    init(_ check: CheckAnswer, program: URL) {
        let claude = Self.claude(check.claude)
        let tailscale = Self.tailscale(check.tailscale)
        let secure = Self.secure(check.tailscale)
        rows = [claude, Self.herdr(check.herdr), tailscale, secure]
        // herdr may be off: setup allows that too.
        canContinue = [claude, tailscale, secure].allSatisfy { $0.mark == .ok }
        let installed = check.service?.installed == true ? check.service?.serviceExe : nil
        hasEarlierInstall = installed.map { !Self.same(URL(filePath: $0), program) } ?? false
    }

    private static func same(_ a: URL, _ b: URL) -> Bool {
        a.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path
    }

    private static func claude(_ c: CheckAnswer.Claude?) -> Row {
        if c?.state == .ok { return Row(name: "Claude Code", mark: .ok, detail: .plain("found")) }
        return Row(
            name: "Claude Code", mark: .needsYou, detail: .badge("NOT FOUND"),
            sentences: ["Install Claude Code and start it once."],
            action: .link(title: "claude.com/claude-code", url: Links.claudeCode))
    }

    /// herdr doesn't block CONTINUE, but step 3 waits for it: the server doesn't answer without.
    private static let goOn = "You can go on. The server starts answering once herdr runs."

    private static func herdr(_ h: CheckAnswer.Herdr?) -> Row {
        if h?.running == true { return Row(name: "herdr", mark: .ok, detail: .plain("running")) }
        if h?.state == .needsYou {
            return Row(
                name: "herdr", mark: .needsYou, detail: .badge("NOT RUNNING"),
                sentences: ["Start herdr in a terminal.", goOn])
        }
        return Row(
            name: "herdr", mark: .needsYou, detail: .badge("NOT FOUND"),
            sentences: [goOn], action: .link(title: "github.com/herdrdev/herdr", url: Links.herdr))
    }

    /// The codes of a Mac that is connected; with any other it isn't, and that one comes alone.
    private static let whileConnected = ["no_name", "tagged", "https_off"]

    /// What's in the way, each code with the backend's sentence.
    private static func problems(_ t: CheckAnswer.Tailscale?) -> [(code: String, sentence: String?)] {
        let codes = t?.problems ?? []
        if codes.isEmpty { return t?.state == .ok ? [] : [("unknown", t?.message)] }
        let sentences = [t?.message] + (t?.notes ?? [])
        return codes.enumerated().map { i, code in (code, i < sentences.count ? sentences[i] : nil) }
    }

    private static func tailscale(_ t: CheckAnswer.Tailscale?) -> Row {
        func needsYou(_ badge: String, _ sentence: String?, _ action: Action? = nil) -> Row {
            Row(
                name: "Tailscale", mark: .needsYou, detail: .badge(badge),
                sentences: [sentence].compactMap(\.self), action: action)
        }
        let problems = problems(t)
        if let first = problems.first, !whileConnected.contains(first.code) {
            return switch first.code {
            case "not_installed":
                needsYou("NOT INSTALLED", nil, .link(title: "tailscale.com/download", url: Links.tailscaleDownload))
            case "signed_out":
                needsYou(
                    "NOT SIGNED IN", "Open Tailscale and sign in. Use the same account as on your phone.",
                    .openTailscale)
            case "not_running": needsYou("NOT CONNECTED", "Open Tailscale.", .openTailscale)
            case "starting": needsYou("NOT CONNECTED", first.sentence, .openTailscale)
            case "switched_off", "not_connected":
                needsYou("NOT CONNECTED", "Tailscale is off. Open Tailscale and switch it on.", .openTailscale)
            case "needs_machine_approval": needsYou("NEEDS APPROVAL", first.sentence)
            default: needsYou("NEEDS YOU", first.sentence)
            }
        }
        // Connected, but tagged or without a name. Certificates have their own row.
        let own = problems.filter { $0.code != "https_off" }
        return Row(
            name: "Tailscale", mark: own.isEmpty ? .ok : .needsYou,
            detail: .plain(t?.login.map { "connected as \($0)" } ?? "connected"),
            sentences: own.compactMap(\.sentence))
    }

    private static func secure(_ t: CheckAnswer.Tailscale?) -> Row {
        let name = "Secure connection (HTTPS certificates)"
        let problems = problems(t)
        guard problems.allSatisfy({ whileConnected.contains($0.code) }) else {
            return Row(name: name, mark: .later, detail: .plain("checked after Tailscale"))
        }
        guard let off = problems.first(where: { $0.code == "https_off" }) else {
            return Row(name: name, mark: .ok, detail: .plain("on"))
        }
        return Row(
            name: name, mark: .needsYou, detail: .badge("OFF"), sentences: [off.sentence].compactMap(\.self),
            action: .adminConsole)
    }
}

enum Links {
    static let claudeCode = URL(string: "https://claude.com/claude-code")!
    static let herdr = URL(string: "https://github.com/herdrdev/herdr")!
    static let tailscaleDownload = URL(string: "https://tailscale.com/download")!
    /// Where HTTPS certificates are turned on (the DNS page of the admin console).
    static let adminConsole = URL(string: "https://login.tailscale.com/admin/dns")!
}
