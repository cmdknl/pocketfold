import Foundation
import Observation

/// One computer: its client and stream, its reconnect and debounced refresh, its loading and error
/// state, and what it reported (agents, pendings, quests, projects, stats). `AppModel` holds one
/// per paired computer and builds the screens from all of them. Every agent and quest id in here
/// carries this computer's host (API/HostIDs.swift).
@MainActor @Observable
final class HostModel {
    enum Link: Equatable {
        case connecting, live, offline
        /// The built-in demo: answered inside the app, never connected (API/Demo.swift).
        case demo
    }

    let config: ServerConfig
    let client: APIClient
    /// As stored: your rename and the pairing link's name.
    var entry: HostEntry

    /// `GET /v0/info`, asked once per start until it answers. Nil before that, and for a backend
    /// older than 0.1.3 (`infoMissing`).
    private(set) var info: Info?
    /// The backend answered 404 on `/v0/info`: older than 0.1.3. No name, no version; fine.
    private(set) var infoMissing = false
    /// Called when the entry changes by itself (a new name from `/v0/info`), so it gets stored.
    var entryChanged: () -> Void = {}

    /// Which name wins: your rename, then the computer's own (`/v0/info`), then the pairing
    /// link's, then the short host name. Never the full host.
    var name: String {
        HostModel.name(rename: entry.rename, info: info?.name ?? entry.infoName, link: entry.linkName, config: config)
    }

    nonisolated static func name(rename: String?, info: String?, link: String?, config: ServerConfig) -> String {
        rename ?? info.flatMap(PairingLink.cleanName) ?? link ?? config.shortName
    }

    private(set) var agents: [Agent] = []
    private(set) var pendings: [String: Pending] = [:]
    private(set) var waitingSince: [String: Date] = [:]
    private(set) var link: Link = .connecting {
        didSet { outage.update(link, now: .now); watchOutage() }
    }
    /// Down for longer than the grace period (`Outage.grace`): offline boxes, dimmed rows, and the
    /// "can't be reached" bar where you'd send something. The header's LINK shows `link` itself.
    private(set) var unreachable = false
    private var outage = Outage()
    private var outageTask: Task<Void, Never>?
    private(set) var lastUpdated: Date?
    private(set) var lastError: PocketError?
    private(set) var hasLoaded = false
    /// Folders new sessions can start in; nil until loaded. Empty when the backend has none
    /// configured or predates starting sessions.
    private(set) var projects: [Project]?
    /// Quests on this computer. Nil when it has none to offer (404, or an answer this app can't
    /// read): then its quest entry points stay hidden.
    private(set) var quests: [Quest]?
    /// Bumped per agent on `messages_appended`; open chats reload when theirs changes.
    private(set) var messageRevision: [String: Int] = [:]

    /// Counts and times for the overview. In memory only, and only while the overview is visible
    /// (`statsWanted`, set by `AppModel`).
    private(set) var stats: Stats?
    /// The backend answered 503 `stats_not_ready`: it is still counting after a start.
    private(set) var statsCounting = false
    /// The backend answered 404 on `/v0/stats`: older than stats. Its numbers stay out of totals.
    private(set) var statsMissing = false
    var statsWanted = false {
        didSet {
            guard statsWanted != oldValue else { return }
            if statsWanted { loadStatsSoon(force: true) } else { dropStats() }
        }
    }
    private var statsTask: Task<Void, Never>?
    private var statsFetchedAt: Date?

    private var runTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?

    init(entry: HostEntry) {
        self.entry = entry
        config = entry.config
        client = APIClient(config: entry.config)
    }

    convenience init(config: ServerConfig) {
        self.init(entry: HostEntry(config: config))
    }

    func agent(_ id: String) -> Agent? { agents.first { $0.id == id } }

    // MARK: - Lifecycle

    func start() {
        guard runTask == nil else { return }
        runTask = Task { await run() }
    }

    func stop() {
        runTask?.cancel()
        runTask = nil
        refreshTask?.cancel()
        link = .connecting
        outage.reset()
        watchOutage()
    }

    func didEnterBackground() {
        stop()
        dropStats()
    }

    func didBecomeActive() {
        start()
        if statsWanted { loadStatsSoon(force: true) }
    }

    private func run() async {
        if config.isDemo { return await runDemo() }
        var backoff: Double = 1
        while !Task.isCancelled {
            link = .connecting
            await refresh()
            if info == nil && !infoMissing && hasLoaded { await loadInfo() }
            do {
                for try await message in EventStream.connect(client) {
                    switch message {
                    case .open:
                        link = .live
                        backoff = 1
                        await refresh()
                    case .event(let event):
                        handle(event)
                    }
                }
            } catch {}
            if Task.isCancelled { break }
            link = .offline
            if lastError == nil { lastError = .unreachable(nil) }
            try? await Task.sleep(for: .seconds(backoff))
            backoff = min(backoff * 2, 30)
        }
    }

    /// Keeps `unreachable` in step with the outage clock: true once the grace period has passed.
    private func watchOutage() {
        outageTask?.cancel()
        outageTask = nil
        guard let remaining = outage.remaining(now: .now) else {
            if unreachable { unreachable = false }
            return
        }
        if remaining == 0 {
            if !unreachable { unreachable = true }
            return
        }
        outageTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled, let self else { return }
            self.unreachable = self.outage.isDown(now: .now)
        }
    }

    /// The demo computer: no stream and no reconnects. The demo backend's events take the
    /// stream's place, so the screens update as they would.
    private func runDemo() async {
        link = .demo
        await refresh()
        if info == nil { await loadInfo() }
        guard let backend = DemoBackend.backend(for: config.host) else { return }
        for await event in backend.events() {
            if Task.isCancelled { break }
            switch event {
            case .statusChanged(let id, let status):
                handle(.statusChanged(id: HostID.make(config.host, id), status: status))
            case .messagesAppended(let id):
                handle(.messagesAppended(id: HostID.make(config.host, id)))
            case .agentsChanged: handle(.agentsChanged)
            case .questsChanged: handle(.questsChanged)
            }
        }
    }

    private func handle(_ event: StreamEvent) {
        switch event {
        case .statusChanged(let id, let status):
            if let i = agents.firstIndex(where: { $0.id == id }) {
                agents[i].status = status
                trackWaiting()
            }
        case .messagesAppended(let id):
            messageRevision[id, default: 0] += 1
        case .agentsChanged, .questsChanged, .unknown:
            break  // the refresh below refetches agents and quests
        }
        scheduleRefresh()
    }

    func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await refresh()
        }
    }

    // MARK: - Data

    func refresh() async {
        do {
            let list = try await client.agents()
            agents = list
            trackWaiting()
            lastUpdated = .now
            lastError = nil
            hasLoaded = true
            if statsWanted { loadStatsSoon(force: false) }
            await loadPendings()
            await loadQuests()
            if projects == nil { await loadProjects() }
        } catch {
            lastError = PocketError.from(error)
            if link == .live { link = .offline }
        }
    }

    private func loadInfo() async {
        do {
            info = try await client.info()
            let own = info?.name.flatMap(PairingLink.cleanName)
            if own != entry.infoName {
                entry.infoName = own
                entryChanged()
            }
        } catch PocketError.server(404, _) {
            infoMissing = true
        } catch {}  // offline or odd: ask again on the next connect
    }

    func loadProjects() async {
        do {
            projects = try await client.projects()
        } catch PocketError.server(404, _) {
            projects = []  // a backend without this endpoint
        } catch {}
    }

    private func loadQuests() async {
        do {
            quests = try await client.quests()
        } catch PocketError.server(404, _) {
            quests = nil
        } catch PocketError.badResponse {
            quests = nil
        } catch {}  // offline: keep what there is
    }

    private func loadPendings() async {
        let client = client
        let blocked = agents.filter { $0.status == .blocked }.map(\.id)
        var found: [String: Pending] = [:]
        await withTaskGroup(of: (String, Pending?).self) { group in
            for id in blocked {
                group.addTask { (id, try? await client.pending(id)) }
            }
            for await (id, pending) in group {
                if let pending { found[id] = pending }
            }
        }
        pendings = found
    }

    private func trackWaiting() {
        let blocked = Set(agents.filter { $0.status == .blocked }.map(\.id))
        waitingSince = waitingSince.filter { blocked.contains($0.key) }
        for id in blocked where waitingSince[id] == nil {
            waitingSince[id] = .now
        }
    }

    // MARK: - Changes the app made, shown before the backend confirms them

    /// A session started from the phone: in the list right away.
    func didStart(_ agent: Agent) {
        if !agents.contains(where: { $0.id == agent.id }) { agents.append(agent) }
        scheduleRefresh()
    }

    func didClose(_ id: String) {
        agents.removeAll { $0.id == id }
        pendings[id] = nil
        trackWaiting()
        scheduleRefresh()
    }

    func didAnswer(_ id: String) {
        if let i = agents.firstIndex(where: { $0.id == id }) {
            agents[i].status = .working
            trackWaiting()
        }
        pendings[id] = nil
        scheduleRefresh()
    }

    func didStartQuest(_ started: StartedQuest) {
        quests = [started.quest] + (quests ?? []).filter { $0.id != started.quest.id }
        if let leader = started.leader, !agents.contains(where: { $0.id == leader.id }) { agents.append(leader) }
        scheduleRefresh()
    }

    /// Its members leave the list; `agents_changed` confirms.
    func didCloseQuest(_ id: String) {
        let members = Quests.memberIDs((quests ?? []).filter { $0.id == id }, agents: agents)
        agents.removeAll { members.contains($0.id) }
        for member in members { pendings[member] = nil }
        quests = quests?.filter { $0.id != id }
        trackWaiting()
        scheduleRefresh()
    }

    // MARK: - Stats

    /// Fetches stats unless they're under 5 s old (`force` ignores that). Retries while the
    /// backend is still counting after a start.
    private func loadStatsSoon(force: Bool) {
        guard statsTask == nil else { return }
        if !force, let at = statsFetchedAt, Date.now.timeIntervalSince(at) < 5 { return }
        statsTask = Task {
            await fetchStats()
            statsTask = nil
        }
    }

    private func fetchStats() async {
        for delay in [1.0, 2.0, 4.0, nil] {
            do {
                let fetched = try await client.stats()
                guard statsWanted, !Task.isCancelled else { return }
                stats = fetched
                statsMissing = false
                statsCounting = false
                statsFetchedAt = .now
                return
            } catch PocketError.server(404, _) {
                statsMissing = true
                break
            } catch PocketError.server(503, "stats_not_ready") {
                statsCounting = true
                guard let delay, !Task.isCancelled else { break }
                try? await Task.sleep(for: .seconds(delay))
            } catch {
                // 404 from an older backend, offline, or a shape this app doesn't know: keep what
                // there is, or show `—`.
                break
            }
        }
        statsCounting = false
        statsFetchedAt = .now
    }

    private func dropStats() {
        statsTask?.cancel()
        statsTask = nil
        stats = nil
        statsCounting = false
        statsFetchedAt = nil
    }
}
