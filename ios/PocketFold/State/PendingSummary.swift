import Foundation

/// What a waiting prompt asks. Uses the backend's parsed `kind`, `tool` and `subject` when present,
/// and otherwise reads it from the screen text: the lines above the option list, without the
/// scrollback above those.
enum PendingSummary {
    /// Short phrase for the home list: "wants Bash", "asks you".
    static func headline(_ pending: Pending) -> String? {
        switch pending.kind {
        case .permission where readsUpload(pending): "wants to read your image"
        case .permission: pending.tool.map { "wants \($0)" } ?? "wants permission"
        case .question: "asks you"
        case .other, .unknown, nil: headline(pending.screen)
        }
    }

    /// The answer screen's request: an optional small label and the large lines below it.
    static func request(_ pending: Pending) -> (label: String?, lines: [String]) {
        guard let subject = pending.subject?.trimmingCharacters(in: .whitespacesAndNewlines),
              !subject.isEmpty else {
            let lines = lines(pending.screen)
            return (lines.first, Array(lines.dropFirst()))
        }
        if readsUpload(pending) { return ("Claude wants to read", ["the image you sent"]) }
        let label: String? = switch pending.kind {
        case .permission: pending.tool.map { "\($0) wants permission" } ?? "Permission"
        case .question: "Question"
        case .other, .unknown, nil: nil
        }
        return (label, subject.components(separatedBy: "\n"))
    }

    /// Up to `max` lines directly above the options, read upward until a boundary: a rule line,
    /// Claude's output markers (`●`, `✻`), an earlier prompt (`❯ text`) or two blank lines.
    static func lines(_ screen: String, max: Int = 4) -> [String] {
        let all = screen.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let end = all.firstIndex(where: isOptionLine) ?? all.count
        var out: [String] = []
        var blanks = 0
        for line in all[..<end].reversed() {
            if line.isEmpty {
                blanks += 1
                if blanks >= 2, !out.isEmpty { break }
                continue
            }
            blanks = 0
            if isBoundary(line) { break }
            if line.hasPrefix("Do you want to proceed") { continue }
            out.append(line)
            if out.count == max { break }
        }
        return out.reversed()
    }

    /// One short phrase for the home list, e.g. "Bash command".
    static func headline(_ screen: String) -> String? {
        lines(screen).first
    }

    /// Claude asking to Read an image sent from the phone (sessions started on the PC ask once).
    static func readsUpload(_ pending: Pending) -> Bool {
        pending.kind == .permission && pending.tool == "Read" && ImageRefs.isUpload(pending.subject)
    }

    /// Options the phone can't complete because they continue with typing in the terminal.
    static func needsTyping(_ label: String) -> Bool {
        let l = label.lowercased()
        return l.hasPrefix("type something") || l.hasPrefix("chat about this")
    }

    private static func isBoundary(_ line: String) -> Bool {
        guard let first = line.first else { return false }
        if "─━═╌┄-_".contains(first), line.allSatisfy({ "─━═╌┄-_ ".contains($0) }) { return true }
        if "●⏺✻✳✢✶*·".contains(first) { return true }
        if first == "❯" || first == ">" { return true }  // an earlier prompt; option lines never get here
        return false
    }

    private static func isOptionLine(_ line: String) -> Bool {
        var s = Substring(line)
        if s.hasPrefix("❯") || s.hasPrefix(">") { s = s.dropFirst().drop { $0 == " " } }
        let digits = s.prefix { $0.isNumber }
        return !digits.isEmpty && s.dropFirst(digits.count).hasPrefix(".")
    }
}
