import Foundation

enum HomeGroup: Int, CaseIterable, Sendable {
    case waiting, working, ready, other

    var label: String {
        switch self {
        case .waiting: "WAITING"
        case .working: "WORKING"
        case .ready: "READY"
        case .other: "OTHER"
        }
    }

    static func of(_ agent: Agent) -> HomeGroup {
        switch agent.status {
        case .blocked: .waiting
        case .working: .working
        case .idle, .done: agent.hasTranscript ? .ready : .other
        case .unknown: .other
        }
    }
}

struct HomeSection: Identifiable, Equatable, Sendable {
    let group: HomeGroup
    let agents: [Agent]
    var id: Int { group.rawValue }
}

enum HomeSections {
    /// Waiting first (longest wait first), then working, ready and other (most recent first).
    /// Empty groups are left out.
    static func build(_ agents: [Agent], waitingSince: [String: Date]) -> [HomeSection] {
        let grouped = Dictionary(grouping: agents, by: HomeGroup.of)
        return HomeGroup.allCases.compactMap { group in
            guard let members = grouped[group], !members.isEmpty else { return nil }
            let sorted: [Agent]
            if group == .waiting {
                sorted = members.sorted { a, b in
                    let ta = waitingSince[a.id] ?? a.lastActivity ?? .distantFuture
                    let tb = waitingSince[b.id] ?? b.lastActivity ?? .distantFuture
                    return ta != tb ? ta < tb : a.title != b.title ? a.title < b.title : a.id < b.id
                }
            } else {
                sorted = members.sorted { a, b in
                    let ta = a.lastActivity ?? .distantPast
                    let tb = b.lastActivity ?? .distantPast
                    return ta != tb ? ta > tb : a.title != b.title ? a.title < b.title : a.id < b.id
                }
            }
            return HomeSection(group: group, agents: sorted)
        }
    }
}

enum Age {
    /// `now`, `5m`, `3h`, `2d`.
    static func short(since date: Date?, now: Date) -> String {
        guard let date else { return "—" }
        let s = max(0, Int(now.timeIntervalSince(date)))
        switch s {
        case ..<60: return "now"
        case ..<3600: return "\(s / 60)m"
        case ..<86400: return "\(s / 3600)h"
        default: return "\(s / 86400)d"
        }
    }
}
