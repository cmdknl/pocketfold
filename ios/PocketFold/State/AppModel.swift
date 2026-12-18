import Foundation
import Observation

enum Route: Hashable {
    case session(String)
    case answer(String)
    case newSession
    case newQuest
}

/// Everything the screens show, built from one `HostModel` per paired computer, plus what isn't
/// per computer: the host list, navigation, the overview switch and pairing. Ids carry their
/// computer (API/HostIDs.swift), so routes and the merged lists stay plain strings and each
/// action finds its computer from the id (`host(for:)`, `client(for:)`).
///
/// Several computers show as one list (docs/design.md section 16): every computer's sessions
/// together, labelled with the computer only when there are two or more. The overview's
/// numbers are added up across computers (`combinedStats`); `singleHost` is left for the header,
/// which names the computer when there is only one.
@MainActor @Observable
final class AppModel {
    typealias Link = HostModel.Link

    /// The paired computers, in the order they were added.
    private(set) var hosts: [HostModel] = []

    /// iPad: the NEW QUEST form as a sheet (the phone pushes it).
    var presentingNewQuest = false
    /// Bumped when cached conversation content must be dropped (long time in the background).
    private(set) var contentEpoch = 0

    var path: [Route] = []
    /// Two columns (iPad, regular width): the list stays on the left, so opening something
    /// replaces the right column instead of stacking on top of it. Set by the root view.
    var splitLayout = false

    /// The overviews on the header switch, ticked in Settings (`overviews`, e.g. `party,tower`).
    var overviews = OverviewKind.list(UserDefaults.standard.string(forKey: AppModel.overviewsKey)) {
        didSet {
            UserDefaults.standard.set(overviews.map(\.rawValue).joined(separator: ","), forKey: Self.overviewsKey)
            if let overviewStop, !overviews.contains(overviewStop) { self.overviewStop = nil }
        }
    }
    /// iPad, regular width: where the header switch stands. Nil is MENU (the two columns).
    /// Remembered across launches.
    var overviewStop: OverviewKind? = AppModel.savedStop() {
        didSet { UserDefaults.standard.set(overviewStop?.rawValue ?? "menu", forKey: Self.stopKey) }
    }

    /// The switch's positions: MENU, then the ticked overviews.
    var stops: [OverviewKind?] { [nil] + overviews }

    /// Two positions: on the overview or not. Turning it on picks the first overview.
    var showOverview: Bool {
        get { overviewStop != nil }
        set { overviewStop = newValue ? (overviewStop ?? overviews[0]) : nil }
    }

    /// One position left (-1) or right (+1), stopping at the ends.
    func step(_ delta: Int) {
        let i = stops.firstIndex(of: overviewStop) ?? 0
        overviewStop = stops[min(stops.count - 1, max(0, i + delta))]
    }

    func setOverview(_ kind: OverviewKind, on: Bool) {
        overviews = OverviewKind.toggled(overviews, kind, on: on)
    }

    private static func savedStop() -> OverviewKind? {
        let d = UserDefaults.standard
        let kinds = OverviewKind.list(d.string(forKey: overviewsKey))
        // Before there were several overviews this was a yes/no for Party.
        let raw = d.string(forKey: stopKey) ?? (d.bool(forKey: "overviewSide") ? kinds.first?.rawValue : nil)
        return raw.flatMap(OverviewKind.init(rawValue:)).flatMap { kinds.contains($0) ? $0 : nil }
    }
    /// Set by the overview while it's on screen; stats are only fetched and kept while it is, by
    /// every computer.
    var overviewVisible = false {
        didSet {
            guard overviewVisible != oldValue else { return }
            for host in hosts { host.statsWanted = overviewVisible }
        }
    }

    private var backgroundedAt: Date?
    private let defaults: UserDefaults

    private static let stopKey = "overviewStop"
    private static let overviewsKey = "overviews"

    /// `hosts` given: those computers, nothing stored (tests). Otherwise the stored list, or the
    /// `-host` launch argument.
    init(hosts configs: [ServerConfig]? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let entries = configs.map { $0.map { HostEntry(config: $0) } }
            ?? HostStore.load(defaults, override: HostStore.launchOverride)
        hosts = entries.map(HostModel.init(entry:))
        for host in hosts { host.entryChanged = { [weak self] in self?.save() } }
        #if DEBUG
        // For simulator screenshots: `-openRoute answer:<id>` or `-openRoute session:<id>`.
        if let route = UserDefaults.standard.string(forKey: "openRoute") {
            let parts = route.split(separator: ":", maxSplits: 1).map(String.init)
            showOverview = route == "overview"
            if parts.count == 2 {
                // A plain backend id means the first computer's.
                let id = parts[1].contains(HostID.separator) || hosts.isEmpty
                    ? parts[1] : HostID.make(hosts[0].config.host, parts[1])
                path = parts[0] == "answer" ? [.answer(id)] : [.session(id)]
            } else if route == "new" {
                path = [.newSession]
            } else if route == "newquest" {
                path = [.newQuest]
            } else if route == "settings" {
                showingSettings = true
            } else if route == "links" {
                showingLinks = true
            } else if route == "add" {
                addComputer()
            }
        }
        // `-pairingLink pocketfold://add?host=…`: the same path as a link from outside, without
        // the system's "Open in Pocket?" prompt, which simctl can't tap.
        // `-pairingDelay 3` holds it back, so it arrives while a sheet is already open.
        if let link = UserDefaults.standard.string(forKey: "pairingLink"), let url = URL(string: link) {
            let delay = UserDefaults.standard.double(forKey: "pairingDelay")
            if delay > 0 {
                Task { try? await Task.sleep(for: .seconds(delay)); openPairingLink(url) }
            } else {
                openPairingLink(url)
            }
        }
        #endif
    }

    // MARK: - Computers

    /// The computer of an agent or quest id.
    func host(for id: String) -> HostModel? {
        guard let host = HostID.host(of: id) else { return nil }
        return hosts.first { $0.config.host == host }
    }

    /// The client for calls about an agent or quest: always its own computer's.
    func client(for id: String) -> APIClient? { host(for: id)?.client }

    /// The computer, when there is exactly one: its name in the header and on the herder card,
    /// and the overview's numbers, which aren't added up across computers yet (step 4).
    var singleHost: HostModel? { hosts.count == 1 ? hosts[0] : nil }

    /// Rows, quest boxes and headers name the computer only when there are two or more.
    var labelsComputers: Bool { hosts.count >= 2 }

    /// The computer's name for a session or quest id, when computers are labelled.
    func computerLabel(_ id: String) -> String? {
        labelsComputers ? host(for: id)?.name : nil
    }

    /// The name for a host string (errors, uploads): the computer's, or the short host name.
    func name(ofHost host: String) -> String {
        hosts.first { $0.config.host == host }?.name ?? ServerConfig.name(of: host)
    }

    /// A session or quest of a computer that is offline: shown dimmed, as today's offline list.
    func isDimmed(_ id: String) -> Bool {
        host(for: id)?.unreachable == true
    }

    /// The computer of a session or quest id, when it can't be reached: the chat and Answer show
    /// the bar and keep send and answer off.
    func unreachableHost(for id: String) -> HostModel? {
        host(for: id).flatMap { $0.unreachable ? $0 : nil }
    }

    /// The header's link state over every computer.
    var linkSummary: LinkSummary { LinkSummary(hosts.map(\.link)) }

    /// A party member or tower tile of a computer that is offline, while others are live.
    func isDimmed(_ member: PartyMember) -> Bool {
        !allOffline && hosts.first { $0.config.host == member.host }?.unreachable == true
    }

    /// Every computer is offline: the whole list dims, as with one computer.
    var allOffline: Bool { !hosts.isEmpty && hosts.allSatisfy(\.unreachable) }

    /// Computers that are offline: each gets the offline box above the list.
    var offlineHosts: [HostModel] { hosts.filter(\.unreachable) }

    /// The computer to name in the full-screen "Can't reach": the first one that failed.
    var firstFailure: HostModel? { hosts.first { $0.lastError != nil } }

    /// Computers new sessions and quests can start on: live ones. Offline ones show, muted.
    func canStart(on host: HostModel) -> Bool { !host.unreachable && host.hasLoaded }

    // MARK: - Merged from every computer

    var agents: [Agent] { hosts.flatMap(\.agents) }

    var pendings: [String: Pending] {
        hosts.count == 1 ? hosts[0].pendings : hosts.reduce(into: [:]) { $0.merge($1.pendings) { a, _ in a } }
    }

    var waitingSince: [String: Date] {
        hosts.count == 1 ? hosts[0].waitingSince : hosts.reduce(into: [:]) { $0.merge($1.waitingSince) { a, _ in a } }
    }

    /// Some computer has answered at least once. Until then the full-screen loading or "can't
    /// reach" shows; after, one computer being down never brings it back.
    var hasLoaded: Bool { hosts.contains { $0.hasLoaded } }

    /// Bumped when an agent's messages change; open chats reload on it.
    func messageRevision(_ id: String) -> Int { host(for: id)?.messageRevision[id] ?? 0 }

    /// The overview's herder, records, today and timeline numbers, every computer's added up by
    /// the rules in docs/multi-host.md (`StatsCombine`). With one computer, its own, as before. Party
    /// members and Tower tiles use their own computer's stats (`stats(forHost:)`).
    var combinedStats: CombinedStats {
        if let only = singleHost {
            return StatsCombine.combine([StatsSource(name: only.name, stats: only.stats, gap: nil)])
        }
        return StatsCombine.combine(hosts.map(statsSource))
    }

    var stats: Stats? { combinedStats.stats }
    var statsCounting: Bool {
        singleHost.map(\.statsCounting) ?? combinedStats.counting
    }

    /// With two or more computers: one can't be reached, is still counting, or has no stats.
    /// An unreachable computer's earlier numbers are left out too.
    private func statsSource(_ host: HostModel) -> StatsSource {
        if host.unreachable { return StatsSource(name: host.name, stats: nil, gap: .unreachable) }
        if let stats = host.stats { return StatsSource(name: host.name, stats: stats) }
        let gap: StatsGap = host.statsCounting ? .counting : host.statsMissing ? .olderBackend : .loading
        return StatsSource(name: host.name, stats: nil, gap: gap)
    }

    func stats(forHost host: String) -> Stats? {
        hosts.first { $0.config.host == host }?.stats
    }

    /// Party members and Tower tiles: one per project per computer, with that computer's numbers.
    func party(now: Date) -> [PartyMember] {
        Overview.party(agents, waitingSince: waitingSince, stats: { self.stats(forHost: $0) },
                       label: { host in self.labelsComputers ? self.name(ofHost: host) : nil }, now: now)
    }

    /// Some computer has project folders: + New session shows.
    var canStartSessions: Bool { hosts.contains { !($0.projects ?? []).isEmpty } }

    /// Pull to refresh: every computer at once.
    func refresh() async {
        await withTaskGroup(of: Void.self) { group in
            for host in hosts { group.addTask { await host.refresh() } }
        }
    }

    var sections: [HomeSection] { HomeSections.build(agents, waitingSince: waitingSince) }

    var waiting: [Agent] { sections.first { $0.group == .waiting }?.agents ?? [] }

    // MARK: - Quests

    /// Quests from every computer that has them; nil when none does.
    var quests: [Quest]? {
        let lists = hosts.compactMap(\.quests)
        return lists.isEmpty ? nil : lists.flatMap { $0 }
    }

    /// NEW QUEST shows when some computer has quests.
    var questsSupported: Bool { hosts.contains { $0.quests != nil } }

    /// Open quests only: closed ones stay in the backend's list for a day, with their members gone.
    private var openQuests: [Quest] { (quests ?? []).filter(\.isOpen) }

    var questBoxes: [QuestBox] { Quests.boxes(openQuests, agents: agents, pendings: pendings) }

    /// Home's groups without quest members: they show in their quest box instead. The status
    /// panel and ANSWER NEXT still count everyone (`sections`, `waiting`).
    var looseSections: [HomeSection] {
        let members = Quests.memberIDs(openQuests, agents: agents)
        return HomeSections.build(agents.filter { !members.contains($0.id) }, waitingSince: waitingSince)
    }

    func membership(_ agentID: String) -> QuestMembership? {
        Quests.membership(agentID, boxes: questBoxes)
    }

    func newQuest() {
        if splitLayout { presentingNewQuest = true } else { path.append(.newQuest) }
    }

    /// After starting a quest: open the leader's chat.
    func didStartQuest(_ started: StartedQuest) {
        host(for: started.quest.id)?.didStartQuest(started)
        presentingNewQuest = false
        if case .newQuest = path.last { path.removeLast() }
        if let leader = started.leader?.id ?? started.quest.party.first(where: \.isLeader)?.agent {
            show(.session(leader))
        }
    }

    /// After closing a quest: its members leave the list, and home shows. `agents_changed` confirms.
    func didCloseQuest(_ id: String) {
        host(for: id)?.didCloseQuest(id)
        path = []
    }

    func agent(_ id: String) -> Agent? { host(for: id)?.agent(id) }

    // MARK: - Setup

    /// A pairing link or scanned code waiting for the user's yes (`PairingSheet`). Never acted on
    /// without it.
    var pairing: Pairing?

    /// `pocketfold://add?host=…`, from the Camera app, a scanned code or anywhere else: ask first.
    /// The question shows on top of whatever sheet is open (`pairingLayer`), which stays as it was.
    func openPairingLink(_ url: URL) {
        switch PairingLink.config(from: url) {
        case .success(let config): pairing = .add(config, name: PairingLink.name(from: url))
        case .failure(let problem): pairing = .problem(problem)
        }
    }

    func isAdded(_ host: String) -> Bool { hosts.contains { $0.config.host == host } }

    /// CONNECT on the setup screen or ADD on a pairing link: checks the host answers, then adds it
    /// next to the others. A host that's already there changes nothing. The error, if it didn't
    /// answer; then nothing changes either.
    func checkAndAdd(_ config: ServerConfig, linkName: String? = nil) async -> PocketError? {
        if isAdded(config.host) {
            finishAdding()
            return nil
        }
        do {
            _ = try await APIClient(config: config).agents()
            add(config, linkName: linkName)
            return nil
        } catch {
            return PocketError.from(error)
        }
    }

    /// Adds a computer next to the others and starts it. Nothing is replaced, except the demo,
    /// which never sits next to a real computer.
    func add(_ config: ServerConfig, linkName: String? = nil) {
        guard !isAdded(config.host) else { return finishAdding() }
        if isDemo { endDemo() }
        let host = HostModel(entry: HostEntry(config: config, linkName: linkName))
        host.entryChanged = { [weak self] in self?.save() }
        host.statsWanted = overviewVisible
        hosts.append(host)
        save()
        host.start()
        finishAdding()
    }

    private func finishAdding() {
        addingHost = false
        pairing = nil
    }

    /// Settings ▸ Computers ▸ FORGET: only the app forgets it; nothing changes on the computer. Its
    /// stream closes, its sessions leave the lists and any open screen of them closes. Forgetting
    /// the last one goes back to the first-launch setup screen.
    func forget(_ host: HostModel) {
        host.stop()
        host.statsWanted = false
        hosts.removeAll { $0 === host }
        save()
        if let i = path.firstIndex(where: { route in
            switch route {
            case .session(let id), .answer(let id): HostID.host(of: id) == host.config.host
            case .newSession, .newQuest: false
            }
        }) {
            path.removeSubrange(i...)
        }
        if hosts.isEmpty {
            path = []
            presentingNewQuest = false
            showingSettings = false
            addingHost = false
        }
    }

    /// RENAME: on this phone only; the host and every id stay as they are. Empty goes back to the
    /// computer's own name.
    func rename(_ host: HostModel, to name: String) {
        host.entry.rename = PairingLink.cleanName(name)
        save()
    }

    /// The demo computer is never stored.
    private func save() {
        HostStore.save(hosts.filter { !$0.config.isDemo }.map(\.entry), defaults)
    }

    // MARK: - The built-in demo (docs/design.md section 19)

    /// The demo is running: its made-up computers are the only ones.
    var isDemo: Bool { hosts.contains { $0.config.isDemo } }

    /// Welcome's "No computer at hand? Try the demo ▸": the two demo computers, macbook and
    /// linuxbox, in memory only. Only with no computer added.
    func startDemo() {
        guard hosts.isEmpty else { return }
        DemoBackend.resetAll()
        let demo = ServerConfig.demoComputers.map { config in
            HostModel(entry: HostEntry(config: config, linkName: config.shortName))
        }
        for host in demo { host.statsWanted = overviewVisible }
        hosts = demo
        addingHost = false
        for host in demo { host.start() }
    }

    /// END DEMO, or adding a real computer: both demo computers are forgotten together and the app
    /// is as before the demo.
    func endDemo() {
        let demo = hosts.filter { $0.config.isDemo }
        guard !demo.isEmpty else { return }
        for host in demo {
            host.stop()
            host.statsWanted = false
        }
        hosts.removeAll { $0.config.isDemo }
        DemoBackend.resetAll()
        if hosts.isEmpty {
            path = []
            presentingNewQuest = false
            showingSettings = false
            showingLinks = false
        }
    }

    /// Settings ▸ Computers ▸ + Add computer: the setup screen over the app, with CANCEL. The
    /// computers stay as they are; CONNECT adds one next to them.
    private(set) var addingHost = false

    /// The setup screen shows on first launch (no computer) and while adding one.
    var showsSetup: Bool { hosts.isEmpty || addingHost }

    func addComputer() {
        showingSettings = false
        addingHost = true
    }

    /// CANCEL on the setup screen: back where it was, nothing changed.
    func cancelAdding() {
        addingHost = false
    }

    // MARK: - Sheets

    /// Settings, a sheet from the header on both layouts.
    var showingSettings = false
    /// The header's list of computers and their state.
    var showingLinks = false

    /// Where a sheet can be presented from. iOS shows one sheet at a time per presenter, so the
    /// pairing question goes on the topmost one instead of being dropped.
    enum SheetLayer {
        case root, settings, newQuest
    }

    var pairingLayer: SheetLayer {
        if showingSettings { return .settings }
        if presentingNewQuest { return .newQuest }
        return .root
    }

    // MARK: - Lifecycle

    func start() {
        for host in hosts { host.start() }
    }

    func didEnterBackground() {
        backgroundedAt = .now
        for host in hosts { host.didEnterBackground() }
    }

    func didBecomeActive() {
        if let since = backgroundedAt, Date.now.timeIntervalSince(since) > 300 {
            contentEpoch += 1
        }
        backgroundedAt = nil
        for host in hosts { host.didBecomeActive() }
    }

    // MARK: - Navigation

    /// The session the right column is about, for the list's selection mark. Two columns only.
    var openAgentID: String? {
        guard splitLayout else { return nil }
        switch path.first {
        case .session(let id), .answer(let id): return id
        case .newSession, .newQuest, nil: return nil
        }
    }

    /// Opens a screen from the home list: pushed on the phone, the right column's new first
    /// screen in two columns.
    func show(_ route: Route) {
        if splitLayout { path = [route] } else { path.append(route) }
    }

    func back() {
        if !path.isEmpty { path.removeLast() }
    }

    func open(_ agent: Agent) {
        show(agent.status == .blocked ? .answer(agent.id) : .session(agent.id))
    }

    func newSession() {
        show(.newSession)
    }

    /// After starting a session: show it in the list right away, and open its chat if the
    /// new-session screen is still showing.
    func didStart(_ agent: Agent) {
        host(for: agent.id)?.didStart(agent)
        if case .newSession = path.last { path[path.count - 1] = .session(agent.id) }
    }

    /// After closing a session: drop it from the list and go home. `agents_changed` confirms it.
    func didClose(_ id: String) {
        host(for: id)?.didClose(id)
        path = []
    }

    /// From the overview: back to the two columns with the member's most relevant session open
    /// (a member is one project on one computer).
    func openProject(_ member: PartyMember) {
        let sessions = member.agents
        guard let target = Overview.target(sessions, waitingSince: waitingSince) else { return }
        leaveOverviewOnIPad()
        open(target)
    }

    /// From the overview's timeline: back to the two columns with that session open.
    func openFromOverview(_ id: String) {
        guard let agent = agent(id) else { return }
        leaveOverviewOnIPad()
        open(agent)
    }

    /// From the overview's ANSWER NEXT: back to the two columns on the next waiting session.
    func answerNextFromOverview() {
        leaveOverviewOnIPad()
        answerNext()
    }

    /// iPad: the session opens in MENU's right column. Phone: it's pushed on top of Party, and
    /// back returns there.
    private func leaveOverviewOnIPad() {
        if splitLayout { showOverview = false }
    }

    func answerNext() {
        guard let next = waiting.first else { return }
        show(.answer(next.id))
    }

    /// After an answer: go to the next waiting session, or back.
    func didAnswer(_ id: String) {
        host(for: id)?.didAnswer(id)
        if let next = waiting.first(where: { $0.id != id }), case .answer = path.last {
            path[path.count - 1] = .answer(next.id)
        } else if !path.isEmpty {
            path.removeLast()
        }
    }
}
