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
        let worker = HostID.make(ServerConfig.demo.host, DemoBackend.worker)
        let asker = HostID.make(ServerConfig.demo.host, DemoBackend.asker)
        // Every route the app calls is answered: reads, writes, and a path that doesn't exist.
        #expect(try await client.agents().count == 2)
        #expect(try await client.info().version == "0.3.0")
        #expect(try await client.projects().map(\.key) == [DemoBackend.project])
        #expect(try await client.quests().count == 1)
        _ = try await client.stats()
        #expect(try await client.messages(worker).messages.count == 4)
        #expect(try await client.fullOutput(worker, message: "m3").text.contains("12 passed"))
        #expect(try await client.pending(asker).tool == "Bash")
        try await client.prompt(worker, text: "Hello")
        try await client.respond(asker, RespondRequest(fingerprint: "demo-prompt", answer: .option(1)))
        _ = try await client.startAgent(project: DemoBackend.project, prompt: nil)
        try await client.close(worker)
        try await client.briefOK(HostID.make(ServerConfig.demo.host, DemoBackend.quest))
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
        let asker = HostID.make(ServerConfig.demo.host, DemoBackend.asker)
        let worker = HostID.make(ServerConfig.demo.host, DemoBackend.worker)
        for _ in 0..<100 where host.pendings[asker] == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(host.pendings[asker]?.subject == "cargo build")
        try await host.client.respond(asker, RespondRequest(fingerprint: "demo-prompt", answer: .option(1)))
        for _ in 0..<100 where host.agent(asker)?.status != .working { try await Task.sleep(for: .milliseconds(20)) }
        #expect(host.agent(asker)?.status == .working)  // the demo's event, as the stream would send it
        let before = host.messageRevision[worker] ?? 0
        try await host.client.prompt(worker, text: "Thanks")
        for _ in 0..<100 where (host.messageRevision[worker] ?? 0) == before {
            try await Task.sleep(for: .milliseconds(20))
        }
        let texts = try await host.client.messages(worker).messages.suffix(2).map(\.body)
        #expect(texts == [.userText("Thanks"), .assistantText(DemoBackend.reply)])
        // A new demo starts from the beginning: nothing carried over.
        app.endDemo()
        app.startDemo()
        let again = try #require(app.hosts.first)
        #expect(try await again.client.messages(worker).messages.count == 4)
        #expect(try await again.client.pending(asker).fingerprint == "demo-prompt")
        app.endDemo()
    }

    @Test func theBundledDataIsInvented() throws {
        let names = ["info", "agents", "projects", "quests", "stats", "worker-messages", "worker-m3-full",
                     "asker-pending", "started-quest", "quest-underway"]
        for name in names {
            let url = try #require(Bundle.main.url(forResource: "demo-\(name)", withExtension: "json"))
            let text = try String(contentsOf: url, encoding: .utf8)
            for real in ["/Users/", "/home/", ".ts.net", "@", "tail"] {
                #expect(!text.contains(real), "\(name) holds \(real)")
            }
        }
    }
}
