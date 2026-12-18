import Foundation
import Testing
@testable import PocketFold

/// The built-in demo (docs/design.md section 19), one test per thing it must never do, and that it
/// behaves like the backend's own `--demo`. Serialized: the demo backend is one per app.
@MainActor
@Suite(.serialized)
struct DemoTests {
    private let mybox = ServerConfig(host: "mybox.ts.net")!

    private func fresh() -> UserDefaults {
        UserDefaults(suiteName: "DemoTests-\(UUID().uuidString)")!
    }

    // MARK: - What it must not do

    @Test func storesNothing() {
        let d = fresh()
        let app = AppModel(hosts: [], defaults: d)
        app.startDemo()
        #expect(app.isDemo && !app.showsSetup)
        app.rename(app.hosts[0], to: "mine")  // anything that saves
        #expect(HostStore.load(d).isEmpty)
        #expect((d.array(forKey: HostStore.key) as? [[String: String]] ?? []).isEmpty)
        // Quit and reopen: the next launch reads the same store and starts at Welcome.
        let reopened = AppModel(hosts: nil, defaults: d)
        #expect(reopened.hosts.isEmpty && reopened.showsSetup && !reopened.isDemo)
        app.endDemo()
    }

    @Test func touchesNoNetwork() async throws {
        let client = APIClient(config: .demo)
        // The demo's session has one way out, and it answers everything itself.
        #expect(client.session.configuration.protocolClasses?.first == DemoURLProtocol.self)
        #expect(ServerConfig.demo.host.hasSuffix(".invalid"))  // would never resolve anyway
        DemoBackend.shared.reset()
        let ready = scoped(DemoBackend.ready)
        let waiting = scoped(DemoBackend.waiting)
        // Every route the app calls is answered: reads, writes, and a path that doesn't exist.
        #expect(try await client.agents().count == 5)
        #expect(try await client.info().version == "0.3.0")
        #expect(try await client.projects().map(\.key) == [DemoBackend.project])
        #expect(try await client.quests().count == 1)
        _ = try await client.stats()
        #expect(try await client.messages(ready).messages.count == 16)
        #expect(try await client.fullOutput(ready, message: "m13").text.contains("14 passed"))
        #expect(try await client.pending(waiting).subject == "git push origin watering-reminders")
        try await client.prompt(ready, text: "Hello")
        try await client.respond(waiting, RespondRequest(fingerprint: DemoBackend.fingerprint, answer: .option(1)))
        _ = try await client.startAgent(project: DemoBackend.project, prompt: nil)
        try await client.close(ready)
        await #expect(throws: PocketError.server(status: 409, code: "wrong_stage")) {
            try await client.briefOK(scoped(DemoBackend.quest))  // the quest is already underway
        }
        await #expect(throws: PocketError.server(status: 400, code: DemoBackend.noPhotosCode)) {
            _ = try await client.uploadImage(Data([1, 2, 3]), contentType: "image/png")
        }
        await #expect(throws: PocketError.server(status: 404, code: "not_found")) {
            _ = try await client.sendJSON("GET", ["nowhere"], body: Optional<PromptRequest>.none)
        }
        DemoBackend.shared.reset()
    }

    @Test func neverSitsNextToARealComputer() {
        let d = fresh()
        // Not offered once a computer is added.
        let withOne = AppModel(hosts: [mybox], defaults: d)
        withOne.startDemo()
        #expect(!withOne.isDemo && withOne.hosts.map(\.config) == [mybox])
        // Adding a real computer ends the demo; only the real one stays, and it is stored.
        let app = AppModel(hosts: [], defaults: d)
        app.startDemo()
        app.add(mybox)
        #expect(!app.isDemo && app.hosts.map(\.config) == [mybox])
        #expect(HostStore.load(d).map(\.host) == ["mybox.ts.net"])
    }

    @Test func neverLooksConnected() async throws {
        let summary = LinkSummary([.demo])
        #expect(summary.label == "DEMO" && !summary.anyLive)
        #expect(summary.accessibilityText == "Demo, not connected to a computer")
        #expect(ComputerState.text(.demo, lastUpdated: .now) == "not a real computer")
        let app = AppModel(hosts: [], defaults: fresh())
        app.startDemo()
        let host = try #require(app.hosts.first)
        for _ in 0..<100 where !host.hasLoaded { try await Task.sleep(for: .milliseconds(20)) }
        #expect(host.link == .demo && host.hasLoaded && !host.unreachable)
        #expect(app.linkSummary.label == "DEMO" && host.name == "DEMO")
        app.endDemo()
        #expect(app.hosts.isEmpty && app.showsSetup)
    }

    // MARK: - Like the backend's --demo

    @Test func answeringAndSendingWorkInMemory() async throws {
        let app = AppModel(hosts: [], defaults: fresh())
        app.startDemo()
        let host = try #require(app.hosts.first)
        let waiting = scoped(DemoBackend.waiting)
        let ready = scoped(DemoBackend.ready)
        for _ in 0..<100 where host.pendings[waiting] == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(host.pendings[waiting]?.tool == "Bash")
        try await host.client.respond(waiting, RespondRequest(fingerprint: DemoBackend.fingerprint, answer: .option(1)))
        for _ in 0..<100 where host.agent(waiting)?.status != .working { try await Task.sleep(for: .milliseconds(20)) }
        #expect(host.agent(waiting)?.status == .working)  // the demo's event, as the stream would send it
        #expect(try await host.client.messages(waiting).messages.last?.body
                == .assistantText("Pushed. The branch is ready for a pull request."))
        let before = host.messageRevision[ready] ?? 0
        try await host.client.prompt(ready, text: "Thanks")
        for _ in 0..<100 where (host.messageRevision[ready] ?? 0) == before {
            try await Task.sleep(for: .milliseconds(20))
        }
        let texts = try await host.client.messages(ready).messages.suffix(2).map(\.body)
        #expect(texts == [.userText("Thanks"), .assistantText(DemoBackend.reply)])
        // A quest member takes a message only "directly", as on a real computer.
        await #expect(throws: PocketError.server(status: 409, code: "member_needs_direct")) {
            try await host.client.prompt(scoped("demo-builder"), text: "Hi")
        }
        // A new demo starts from the beginning: nothing carried over.
        app.endDemo()
        app.startDemo()
        let again = try #require(app.hosts.first)
        #expect(try await again.client.messages(ready).messages.count == 16)
        #expect(try await again.client.pending(waiting).fingerprint == DemoBackend.fingerprint)
        app.endDemo()
    }

    /// The written data decodes with the app's own types, and the history is today's, in UTC.
    @Test func theDataFitsTheAPI() async throws {
        DemoBackend.shared.reset()
        let client = APIClient(config: .demo)
        let agents = try await client.agents()
        #expect(agents.filter { $0.quest == nil }.map(\.status) == [.blocked, .working, .idle])
        #expect(agents.allSatisfy { $0.project == DemoBackend.project && $0.lastActivity != nil })
        for agent in agents { _ = try await client.messages(agent.id) }
        let quest = try #require(try await client.quests().first)
        #expect(quest.goal == "Seed swap listings" && quest.stage == .underway)
        let stats = try await client.stats()
        #expect(stats.timeZone == "UTC" && stats.week.days.count == 7 && stats.week.hourly.allSatisfy { $0.count == 24 })
        #expect(stats.today == stats.week.days.last && stats.sessions.count == 6)
        #expect(Date().timeIntervalSince(stats.generatedAt) < 60)
        #expect(stats.projects[0].today.workedMinutes > 0)
        DemoBackend.shared.reset()
    }

    @Test func theBundledDataIsInvented() throws {
        let urls = Bundle.main.urls(forResourcesWithExtension: "json", subdirectory: nil)?
            .filter { $0.lastPathComponent.hasPrefix("demo-") } ?? []
        #expect(urls.count == 11)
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

    private func scoped(_ id: String) -> String { HostID.make(ServerConfig.demo.host, id) }
}
