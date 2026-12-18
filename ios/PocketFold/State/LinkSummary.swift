import Foundation

/// The header's link state over every computer (docs/design.md section 16). With one computer it
/// reads as before: `LINK`, `…`, `OFFLINE`. With several: `LINK` when all are live, `LINK 2/3`
/// when some are, and `…` or `OFFLINE` when none is.
struct LinkSummary: Equatable, Sendable {
    let live: Int
    let connecting: Int
    let total: Int
    /// The built-in demo is running: the header says DEMO, never LINK.
    let demo: Bool

    init(_ links: [HostModel.Link]) {
        demo = links.contains(.demo)
        live = links.filter { $0 == .live }.count
        connecting = links.filter { $0 == .connecting }.count
        total = links.count
    }

    var label: String {
        if demo { return "DEMO" }
        if live > 0 { return live == total ? "LINK" : "LINK \(live)/\(total)" }
        return connecting > 0 || total == 0 ? "…" : "OFFLINE"
    }

    /// The square is filled while any computer is live.
    var anyLive: Bool { live > 0 }

    var accessibilityText: String {
        if demo { return "Demo, not connected to a computer" }
        if live > 0 { return live == total ? "Connected" : "\(live) of \(total) computers connected" }
        return connecting > 0 || total == 0 ? "Connecting" : "Offline"
    }
}

/// One computer's state as a word, for the link list and Settings ▸ Computers.
enum ComputerState {
    static func text(_ link: HostModel.Link, lastUpdated: Date?) -> String {
        switch link {
        case .live: return "LINK"
        case .demo: return "not a real computer"
        case .connecting: return "connecting…"
        case .offline:
            guard let lastUpdated else { return "OFFLINE" }
            return "OFFLINE · last updated \(lastUpdated.formatted(date: .omitted, time: .shortened))"
        }
    }
}

/// When a computer stopped answering, so one dropped stream that reconnects at once doesn't flash
/// "can't be reached". The clock starts at the first failure, keeps running through reconnect
/// attempts, and stops once the stream is live again.
struct Outage: Equatable {
    /// Long enough for one reconnect (1 s backoff plus the connect), short enough that a send
    /// you're about to make doesn't go out into nothing.
    static let grace: TimeInterval = 5

    private(set) var since: Date?

    mutating func update(_ link: HostModel.Link, now: Date) {
        switch link {
        case .live, .demo: since = nil
        case .offline: if since == nil { since = now }
        case .connecting: break  // a reconnect attempt: still down until it opens
        }
    }

    /// Going to the background stops the stream; coming back starts a fresh grace period.
    mutating func reset() { since = nil }

    func isDown(now: Date) -> Bool {
        since.map { now.timeIntervalSince($0) >= Self.grace } ?? false
    }

    /// How long until `isDown` turns true, for the timer that flips it.
    func remaining(now: Date) -> TimeInterval? {
        since.map { max(0, Self.grace - now.timeIntervalSince($0)) }
    }
}

extension ComputerState {
    /// The first line of the bar in a chat, Answer, New session or New quest whose computer is
    /// down: `macbook can't be reached · last updated 17:31`.
    static func unreachable(_ name: String, lastUpdated: Date?) -> String {
        guard let lastUpdated else { return "\(name) can't be reached" }
        return "\(name) can't be reached · last updated \(lastUpdated.formatted(date: .omitted, time: .shortened))"
    }

    static let unreachableDetail = "You can read, but not send or answer until it's back."
}
