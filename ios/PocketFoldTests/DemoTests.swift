import Foundation
import Testing
@testable import PocketFold

/// The built-in demo (docs/design.md section 19), one test per thing it must never do, and that its
/// two made-up computers behave like a backend. Serialized: the demo backends are one per app.
@MainActor
@Suite(.serialized)
struct DemoTests {
    private let mybox = ServerConfig(host: "mybox.ts.net")!
    private let macbook = ServerConfig.demoComputers[0]
    private let linuxbox = ServerConfig.demoComputers[1]

    private func fresh() -> UserDefaults {
        UserDefaults(suiteName: "DemoTests-\(UUID().uuidString)")!
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<150 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
    }

    // MARK: - What it must not do

    @Test func storesNothing() {
        let d = fresh()
        let app = AppModel(hosts: [], defaults: d)
        app.startDemo()
        #expect(app.isDemo && !app.showsSetup && app.hosts.count == 2)
        app.rename(app.hosts[0], to: "mine")  // anything that saves
        #expect(HostStore.load(d).isEmpty)
        #expect((d.array(forKey: HostStore.key) as? [[String: String]] ?? []).isEmpty)
        // Quit and reopen: the next launch reads the same store and starts at Welcome.
        let reopened = AppModel(hosts: nil, defaults: d)
        #expect(reopened.hosts.isEmpty && reopened.showsSetup && !reopened.isDemo)
        app.endDemo()
    }

    @Test func touchesNoNetwork() async throws {
        DemoBackend.resetAll()
        for config in ServerConfig.demoComputers {
            let client = APIClient(config: config)
            // Each demo session has one way out, and it answers everything itself.
            #expect(client.session.configuration.protocolClasses?.first == DemoURLProtocol.self)
            #expect(config.host.hasSuffix(".invalid"))  // would never resolve anyway
            #expect(try await !client.agents().isEmpty)
            #expect(try await client.info().version == "0.3.0")
            #expect(try await !client.projects().isEmpty)
            _ = try await client.quests()
            _ = try await client.stats()
            await #expect(throws: PocketError.server(status: 400, code: DemoBackend.noPhotosCode)) {
                _ = try await client.uploadImage(Data([1, 2, 3]), contentType: "image/png")
            }
            await #expect(throws: PocketError.server(status: 404, code: "not_found")) {
                _ = try await client.sendJSON("GET", ["nowhere"], body: Optional<PromptRequest>.none)
            }
        }
        // Every route of the computer with the prompt and the quest.
        let client = APIClient(config: macbook)
        let ready = scoped(macbook, DemoBackend.ready)
        let waiting = scoped(macbook, DemoBackend.waiting)
        #expect(try await client.messages(ready).messages.count == 16)
        #expect(try await client.fullOutput(ready, message: "m13").text.contains("14 passed"))
        #expect(try await client.pending(waiting).subject == "git push origin watering-reminders")
        try await client.prompt(ready, text: "Hello")
        try await client.respond(waiting, RespondRequest(fingerprint: DemoBackend.fingerprint, answer: .option(1)))
        _ = try await client.startAgent(project: DemoBackend.project, prompt: nil)
        try await client.close(ready)
        await #expect(throws: PocketError.server(status: 409, code: "wrong_stage")) {
            try await client.briefOK(scoped(macbook, DemoBackend.quest))  // already underway
        }
        // A demo host that doesn't exist is answered too, with 404, never by the network.
        let stray = APIClient(config: ServerConfig(host: "other.demo.invalid")!)
        await #expect(throws: PocketError.server(status: 404, code: "not_found")) { _ = try await stray.agents() }
        DemoBackend.resetAll()
    }

    @Test func neverSitsNextToARealComputer() {
        let d = fresh()
        // Not offered once a computer is added.
        let withOne = AppModel(hosts: [mybox], defaults: d)
        withOne.startDemo()
        #expect(!withOne.isDemo && withOne.hosts.map(\.config) == [mybox])
        // Adding a real computer ends the demo, both computers; only the real one stays, stored.
        let app = AppModel(hosts: [], defaults: d)
        app.startDemo()
        #expect(app.hosts.map(\.config) == ServerConfig.demoComputers)
        app.add(mybox)
        #expect(!app.isDemo && app.hosts.map(\.config) == [mybox])
        #expect(HostStore.load(d).map(\.host) == ["mybox.ts.net"])
    }

    @Test func neverLooksConnected() async throws {
        let summary = LinkSummary([.demo, .demo])
        #expect(summary.label == "DEMO" && !summary.anyLive)
        #expect(summary.accessibilityText == "Demo, not connected to a computer")
        #expect(ComputerState.text(.demo, lastUpdated: .now) == "not a real computer")
        let app = AppModel(hosts: [], defaults: fresh())
        app.startDemo()
        try await waitFor { app.hosts.allSatisfy(\.hasLoaded) }
        for host in app.hosts { #expect(host.link == .demo && host.hasLoaded && !host.unreachable) }
        #expect(app.linkSummary.label == "DEMO" && app.hosts.map(\.name) == ["macbook", "linuxbox"])
        // END DEMO: both go, together.
        app.endDemo()
        #expect(app.hosts.isEmpty && app.showsSetup)
    }

    // MARK: - Like a backend

    @Test func answeringAndSendingWorkInMemory() async throws {
        let app = AppModel(hosts: [], defaults: fresh())
        app.startDemo()
        let host = try #require(app.hosts.first { $0.config == macbook })
        let waiting = scoped(macbook, DemoBackend.waiting)
        let ready = scoped(macbook, DemoBackend.ready)
        try await waitFor { host.pendings[waiting] != nil }
        #expect(host.pendings[waiting]?.tool == "Bash")
        try await host.client.respond(waiting, RespondRequest(fingerprint: DemoBackend.fingerprint, answer: .option(1)))
        try await waitFor { host.agent(waiting)?.status == .working }
        #expect(host.agent(waiting)?.status == .working)  // the demo's event, as the stream would send it
        #expect(try await host.client.messages(waiting).messages.last?.body
                == .assistantText("Pushed. The branch is ready for a pull request."))
        let before = host.messageRevision[ready] ?? 0
        try await host.client.prompt(ready, text: "Thanks")
        try await waitFor { (host.messageRevision[ready] ?? 0) != before }
        let texts = try await host.client.messages(ready).messages.suffix(2).map(\.body)
        #expect(texts == [.userText("Thanks"), .assistantText(DemoBackend.reply)])
        // A quest member takes a message only "directly", as on a real computer.
        await #expect(throws: PocketError.server(status: 409, code: "member_needs_direct")) {
            try await host.client.prompt(scoped(macbook, "demo-builder"), text: "Hi")
        }
        // A new demo starts from the beginning: nothing carried over.
        app.endDemo()
        app.startDemo()
        let again = try #require(app.hosts.first { $0.config == macbook })
        #expect(try await again.client.messages(ready).messages.count == 16)
        #expect(try await again.client.pending(waiting).fingerprint == DemoBackend.fingerprint)
        app.endDemo()
    }

    /// The written data decodes with the app's own types, shows a believable mix, and the history
    /// is today's, in UTC.
    @Test func theDataFitsTheAPI() async throws {
        DemoBackend.resetAll()
        var all: [Agent] = []
        for config in ServerConfig.demoComputers {
            let client = APIClient(config: config)
            let agents = try await client.agents()
            for agent in agents { _ = try await client.messages(agent.id) }
            all += agents
            let stats = try await client.stats()
            #expect(stats.timeZone == "UTC" && stats.week.days.count == 7 && stats.week.hourly.allSatisfy { $0.count == 24 })
            #expect(stats.today == stats.week.days.last && !stats.sessions.isEmpty)
            #expect(Date().timeIntervalSince(stats.generatedAt) < 60)
        }
        #expect(all.count == 13)
        #expect(all.filter { $0.status == .blocked }.count == 1)
        #expect(all.filter { $0.status == .working }.count == 2)
        #expect(all.filter { $0.status == .idle }.count == 10)
        // Six projects, each with its own letters and colour.
        let projects = Set(all.map(\.project))
        #expect(projects.count == 6)
        let badges = projects.map { BadgeStyle(project: $0) }
        #expect(Set(badges.map(\.letters)).count == 6 && Set(badges.map(\.colorIndex)).count == 6)
        // Ages from now to three weeks.
        let ages = all.compactMap(\.lastActivity).map { Date().timeIntervalSince($0) / 86_400 }
        #expect(ages.count == 13 && ages.min()! < 0.01 && ages.max()! > 20)
        let quest = try #require(try await APIClient(config: macbook).quests().first)
        #expect(quest.goal == "Seed swap listings" && quest.stage == .underway)
        #expect(try await APIClient(config: linuxbox).quests().isEmpty)
        DemoBackend.resetAll()
    }

    @Test func theBundledDataIsInvented() throws {
        let urls = Bundle.main.urls(forResourcesWithExtension: "json", subdirectory: nil)?
            .filter { $0.lastPathComponent.hasPrefix("demo-") } ?? []
        #expect(urls.count == 22)
        for url in urls {
            let text = try String(contentsOf: url, encoding: .utf8)
            for real in ["/Users/", "/home/", ".ts.net", "tail1", "Europe/"] {
                #expect(!text.contains(real), "\(url.lastPathComponent) holds \(real)")
            }
            // A login looks like an email address (an npm `name@version` doesn't).
            #expect(text.firstMatch(of: /[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+\.[A-Za-z]{2,}/) == nil,
                    "\(url.lastPathComponent) holds an address")
        }
    }

    private func scoped(_ config: ServerConfig, _ id: String) -> String { HostID.make(config.host, id) }
}
