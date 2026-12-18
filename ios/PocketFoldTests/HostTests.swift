import Foundation
import Testing
@testable import PocketFold

/// Every string inside a decoded value, found by reflection, so a new field can't hide.
private func strings(in value: Any) -> [String] {
    if let s = value as? String { return [s] }
    return Mirror(reflecting: value).children.flatMap { strings(in: $0.value) }
}

/// Ids carry their computer (API/HostIDs.swift). In the fixtures every agent or quest id starts
/// with `ID-`, and every id that stays plain starts with `KEEP-`.
struct HostIDTests {
    private let client = APIClient(config: ServerConfig(host: "linuxbox.ts.net")!)

    private static let agent = #"""
        {"id":"ID-agent","title":"T","project":"p","status":"blocked","has_transcript":true,
         "quest":{"id":"ID-quest-on-agent","goal":"g","stage":"brief"},"role":{"name":"BUILDER","leads":false}}
        """#

    private static let quest = #"""
        {"id":"ID-quest","project":"p","goal":"g","stage":"underway",
         "roles":[{"name":"STRATEGIST","leads":true,"state":"live","agent":"ID-leader-role"},
                  {"name":"BUILDER","state":"live","agent":"ID-builder-role"},{"name":"REVIEWER","state":"not_started"}]}
        """#

    /// One fixture per response type the client decodes, and per stream event.
    private func decodeAll() throws -> [(name: String, json: String, value: Any)] {
        func run<T: Decodable & HostScoped>(_ type: T.Type, _ json: String) throws -> (String, String, Any) {
            (String(describing: type), json, try client.decode(type, from: Data(json.utf8)))
        }
        return [
            try run(AgentList.self, #"{"agents":[\#(Self.agent)]}"#),
            try run(StartedAgent.self, #"{"agent":\#(Self.agent),"prompt_sent":true}"#),
            try run(QuestList.self, #"{"quests":[\#(Self.quest)]}"#),
            try run(StartedQuest.self, #"{"quest":\#(Self.quest),"leader":\#(Self.agent)}"#),
            try run(MessagePage.self, #"""
                {"messages":[{"id":"KEEP-message","body":{"kind":"tool_call","tool":"Bash","summary":"ls","call_id":"KEEP-call"}},
                             {"id":"KEEP-message-2","body":{"kind":"tool_result","tool":"Bash","preview":"x","truncated":true,"is_error":false,"call_id":"KEEP-call"}}],
                 "next_before":"KEEP-cursor"}
                """#),
            try run(FullToolOutput.self, #"{"id":"KEEP-message","text":"full"}"#),
            try run(Pending.self, #"{"fingerprint":"KEEP-fingerprint","screen":"Allow?","options":[{"number":1,"label":"Yes"}],"kind":"permission","tool":"Bash","subject":"ls"}"#),
            try run(ProjectList.self, #"{"projects":[{"key":"pocketfold"}]}"#),
            try run(UploadedImage.self, #"{"id":"KEEP-image"}"#),
            try run(Stats.self, OverviewTests.statsJSON
                .replacingOccurrences(of: #""agent":"term_1""#, with: #""agent":"ID-stats-agent""#)
                .replacingOccurrences(of: #""session_id":"75e0""#, with: #""session_id":"KEEP-claude-session""#)),
            try run(StreamEvent.self, #"{"type":"agents_changed"}"#),
            try run(StreamEvent.self, #"{"type":"status_changed","id":"ID-status","status":"working"}"#),
            try run(StreamEvent.self, #"{"type":"messages_appended","id":"ID-messages","after":"KEEP-message"}"#),
            try run(StreamEvent.self, #"{"type":"quests_changed"}"#),
            try run(StreamEvent.self, #"{"type":"something_new","id":"KEEP-unknown"}"#),
        ]
    }

    @Test func everyAgentAndQuestIDCarriesItsHost() throws {
        var scoped = 0
        for (name, json, value) in try decodeAll() {
            let found = strings(in: value)
            let marked = json.components(separatedBy: "\"ID-").count - 1
            #expect(!found.contains { $0.hasPrefix("ID-") }, "\(name) has an id without its host: \(found.filter { $0.hasPrefix("ID-") })")
            #expect(found.filter { $0.hasPrefix("linuxbox.ts.net/ID-") }.count == marked, "\(name): \(found)")
            #expect(!found.contains { $0.contains("/KEEP-") }, "\(name) gave a host to an id that stays plain")
            scoped += marked
        }
        #expect(scoped == 15)  // the fixtures do hold ids: agents and their quests 3 × 2, quests and roles 2 × 3, stats, events × 2
    }

    /// Every id-like field in the API contract is either given a host or deliberately kept plain.
    /// A new one fails here until it's sorted into one of the two lists (and handled in HostIDs.swift).
    @Test func everyIDFieldInTheContractIsSorted() throws {
        let prefixed: Set = ["Agent.id", "AgentQuest.id", "Quest.id", "QuestRole.agent", "SessionStats.agent",
                             "StartedAgent.agent", "StartedQuest.leader", "StreamEvent.id"]
        let plain: Set = ["FullToolOutput.id", "Message.id", "MessageBody.call_id", "MessagePage.next_before",
                          "SessionStats.session_id", "UploadedImage.id"]
        let url = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../docs/api/openapi.json").standardized
        let doc = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let schemas = try #require((doc["components"] as? [String: Any])?["schemas"] as? [String: Any])
        var fields: Set<String> = []
        func walk(_ schema: String, _ node: Any?) {
            guard let node = node as? [String: Any] else { return }
            for (key, value) in node["properties"] as? [String: Any] ?? [:] {
                if key == "id" || key.hasSuffix("_id") || key == "agent" || key == "leader" || key.hasSuffix("before") {
                    fields.insert("\(schema).\(key)")
                }
                walk(schema, value)
            }
            for key in ["items", "oneOf", "anyOf", "allOf"] {
                if let list = node[key] as? [Any] { list.forEach { walk(schema, $0) } } else { walk(schema, node[key]) }
            }
        }
        for (name, schema) in schemas { walk(name, schema) }
        let unsorted = fields.subtracting(prefixed).subtracting(plain)
        #expect(unsorted.isEmpty, "id fields not sorted into prefixed or plain: \(unsorted.sorted())")
        #expect(fields.isSuperset(of: prefixed))

        // And every stream event in the contract has a fixture above.
        let events = try #require((schemas["StreamEvent"] as? [String: Any])?["oneOf"] as? [[String: Any]])
        let types = events.compactMap { (($0["properties"] as? [String: Any])?["type"] as? [String: Any])?["enum"] as? [String] }.flatMap { $0 }
        let covered = try decodeAll().map(\.json)
        for type in types {
            #expect(covered.contains { $0.contains(#""type":"\#(type)""#) }, "no fixture for stream event \(type)")
        }
    }

    @Test func callsStripTheHostAndRefuseOtherComputers() throws {
        #expect(try client.local("linuxbox.ts.net/term_abc") == "term_abc")
        #expect(try client.local("linuxbox.ts.net/odd/id") == "odd/id")
        #expect(throws: PocketError.wrongHost) { try client.local("mybox.ts.net/term_abc") }
        #expect(throws: PocketError.wrongHost) { try client.local("term_abc") }
        #expect(throws: PocketError.wrongHost) { try client.local("linuxbox.ts.net/") }
        // A port is part of the host; the separator can't be.
        let local = APIClient(config: ServerConfig(host: "127.0.0.1:8743")!)
        #expect(try local.local("127.0.0.1:8743/term_1") == "term_1")
        #expect(HostID.split("127.0.0.1:8743/term_1")?.host == "127.0.0.1:8743")
        #expect(ServerConfig(host: "a.ts.net/x") == nil)
    }
}

/// The host list in UserDefaults, and the move from the old single `host` key.
struct HostStoreTests {
    private func fresh() -> UserDefaults {
        let name = "HostStoreTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func movesTheOldSingleHostIntoTheList() {
        let d = fresh()
        d.set("linuxbox.tail1234.ts.net", forKey: "host")
        #expect(HostStore.load(d).map(\.host) == ["linuxbox.tail1234.ts.net"])
        #expect(d.object(forKey: "host") == nil)
        #expect(d.array(forKey: "hosts") as? [[String: String]] == [["host": "linuxbox.tail1234.ts.net"]])
        // The next launch reads the list.
        #expect(HostStore.load(d).map(\.host) == ["linuxbox.tail1234.ts.net"])
    }

    @Test func nothingStoredMeansNoHosts() {
        let d = fresh()
        #expect(HostStore.load(d).isEmpty)
        #expect(d.object(forKey: "hosts") == nil)
        // An unusable old value is dropped rather than kept around.
        d.set("not a host", forKey: "host")
        #expect(HostStore.load(d).isEmpty)
        #expect(d.object(forKey: "host") == nil)
    }

    @Test func theListWinsAndKeepsItsOrder() {
        let d = fresh()
        HostStore.save([ServerConfig(host: "linuxbox.ts.net")!, ServerConfig(host: "mybox.ts.net")!].map { HostEntry(config: $0) }, d)
        d.set("old.ts.net", forKey: "host")
        #expect(HostStore.load(d).map(\.host) == ["linuxbox.ts.net", "mybox.ts.net"])
        #expect(d.object(forKey: "host") == nil)
        HostStore.save([], d)
        #expect(HostStore.load(d).isEmpty)
    }

    @Test func theLaunchArgumentWinsAndMovesNothing() {
        let d = fresh()
        d.set("linuxbox.ts.net", forKey: "host")
        #expect(HostStore.load(d, override: "127.0.0.1:8743").map(\.host) == ["127.0.0.1:8743"])
        #expect(d.string(forKey: "host") == "linuxbox.ts.net")
    }

    @Test func renamesAndLinkNamesAreStored() {
        let d = fresh()
        let linuxbox = HostEntry(config: ServerConfig(host: "linuxbox.ts.net")!, rename: "desk", infoName: "own", linkName: "link")
        HostStore.save([linuxbox, HostEntry(config: ServerConfig(host: "mybox.ts.net")!)], d)
        let loaded = HostStore.load(d)
        #expect(loaded == [linuxbox, HostEntry(config: ServerConfig(host: "mybox.ts.net")!)])
        // The launch argument keeps a stored rename for the same host.
        #expect(HostStore.load(d, override: "linuxbox.ts.net,127.0.0.1:8746").map(\.rename) == ["desk", nil])
        // A duplicate entry is dropped.
        d.set([["host": "mybox.ts.net"], ["host": "MYBOX.ts.net"]], forKey: "hosts")
        #expect(HostStore.load(d).map(\.host) == ["mybox.ts.net"])
    }
}

/// Settings ▸ Computers and pairing: adding never replaces, forgetting closes what was open.
@MainActor
struct ComputerListTests {
    private let linuxbox = ServerConfig(host: "linuxbox.ts.net")!
    private let mybox = ServerConfig(host: "mybox.ts.net")!

    private func fresh() -> UserDefaults {
        let name = "ComputerListTests-\(UUID().uuidString)"
        return UserDefaults(suiteName: name)!
    }

    @Test func addingPutsTheComputerNextToTheOthers() {
        let d = fresh()
        let app = AppModel(hosts: [], defaults: d)
        #expect(app.showsSetup)
        app.add(linuxbox)
        app.path = [.session("linuxbox.ts.net/a")]
        app.addComputer()
        #expect(app.showsSetup)
        app.add(mybox, linkName: "Mybox")
        #expect(app.hosts.map(\.config) == [linuxbox, mybox])
        #expect(HostStore.load(d).map(\.host) == ["linuxbox.ts.net", "mybox.ts.net"])
        #expect(!app.showsSetup && app.path == [.session("linuxbox.ts.net/a")])  // nothing replaced
        #expect(app.hosts[1].name == "Mybox")
    }

    @Test func aHostThatIsThereChangesNothing() async {
        let d = fresh()
        let app = AppModel(hosts: [], defaults: d)
        app.add(linuxbox)
        app.rename(app.hosts[0], to: "desk")
        app.addComputer()
        #expect(await app.checkAndAdd(linuxbox, linkName: "other") == nil)  // no request needed
        #expect(app.hosts.count == 1 && app.hosts[0].name == "desk" && app.hosts[0].entry.linkName == nil)
        #expect(!app.showsSetup)
    }

    @Test func aHostThatDoesNotAnswerIsNotAdded() async {
        let d = fresh()
        let app = AppModel(hosts: [], defaults: d)
        app.add(linuxbox)
        app.addComputer()
        #expect(await app.checkAndAdd(ServerConfig(host: "127.0.0.1:1")!) == .unreachable(.cannotConnectToHost))  // refused
        #expect(app.hosts.map(\.config) == [linuxbox] && app.showsSetup)
        app.cancelAdding()
        #expect(!app.showsSetup)
    }

    @Test func forgettingClosesItsScreensAndTheLastGoesBackToSetup() {
        let d = fresh()
        let app = AppModel(hosts: [], defaults: d)
        app.add(linuxbox)
        app.add(mybox)
        app.path = [.session("linuxbox.ts.net/a"), .answer("mybox.ts.net/b"), .session("mybox.ts.net/b")]
        app.forget(app.hosts[1])
        #expect(app.hosts.map(\.config) == [linuxbox] && HostStore.load(d).map(\.host) == ["linuxbox.ts.net"])
        #expect(app.path == [.session("linuxbox.ts.net/a")])
        app.showingSettings = true
        app.forget(app.hosts[0])
        #expect(app.hosts.isEmpty && app.showsSetup && app.path.isEmpty && !app.showingSettings)
    }

    @Test func renamingChangesOnlyTheName() {
        let d = fresh()
        let app = AppModel(hosts: [], defaults: d)
        app.add(linuxbox)
        let host = app.hosts[0]
        let client = host.client
        #expect(host.name == "linuxbox")
        app.rename(host, to: "  My   desk ")
        #expect(host.name == "My desk" && host.config == linuxbox && host.client === client)
        #expect(HostStore.load(d).first?.rename == "My desk")
        app.rename(host, to: "")
        #expect(host.name == "linuxbox" && HostStore.load(d).first?.rename == nil)
    }

    @Test func pairingAsksToAddNextToTheOthers() {
        #expect(PairingText.question("mybox", others: []) == "Add mybox?")
        #expect(PairingText.question("mybox", others: ["linuxbox"]) == "Add mybox next to linuxbox?")
        #expect(PairingText.question("mybox", others: ["linuxbox", "macbook"]) == "Add mybox next to your other computers?")
        let app = AppModel(hosts: [linuxbox])
        app.openPairingLink(URL(string: "pocketfold://add?host=mybox.ts.net&name=My%20box")!)
        #expect(app.pairing == .add(mybox, name: "My box"))
    }

    @Test func pairingGoesOnTheTopmostSheet() {
        let app = AppModel(hosts: [linuxbox], defaults: fresh())
        #expect(app.pairingLayer == .root)
        app.showingSettings = true
        app.openPairingLink(URL(string: "pocketfold://add?host=mybox.ts.net")!)
        #expect(app.pairingLayer == .settings && app.pairing != nil && app.showingSettings)
        app.showingSettings = false
        app.presentingNewQuest = true
        #expect(app.pairingLayer == .newQuest)
        app.add(mybox)
        #expect(app.pairing == nil && app.presentingNewQuest)  // adding leaves the form open
    }
}

/// Which name wins: rename, then the computer's own, then the pairing link's, then the host.
struct ComputerNameTests {
    private let config = ServerConfig(host: "linuxbox.tail1234.ts.net")!

    @Test func nameOrder() {
        #expect(HostModel.name(rename: "desk", info: "Linuxbox box", link: "link", config: config) == "desk")
        #expect(HostModel.name(rename: nil, info: "Linuxbox box", link: "link", config: config) == "Linuxbox box")
        #expect(HostModel.name(rename: nil, info: nil, link: "link", config: config) == "link")
        #expect(HostModel.name(rename: nil, info: nil, link: nil, config: config) == "linuxbox")
        #expect(HostModel.name(rename: nil, info: "  ", link: nil, config: config) == "linuxbox")
    }

    @Test func linkNamesAreCleaned() {
        func name(_ link: String) -> String? { PairingLink.name(from: URL(string: link)!) }
        #expect(name("pocketfold://add?host=a.ts.net&name=linuxbox") == "linuxbox")
        #expect(name("pocketfold://add?host=a.ts.net&name=Caf%C3%A9%20box") == "Café box")
        #expect(name("pocketfold://add?host=a.ts.net&name=a%0Ab%09%20c") == "ab c")
        #expect(name("pocketfold://add?host=a.ts.net&name=%20%20") == nil)
        #expect(name("pocketfold://add?host=a.ts.net") == nil)
        #expect(name("pocketfold://add?host=a.ts.net&name=" + String(repeating: "x", count: 50))?.count == 32)
        // The host check is unchanged by a name.
        #expect(PairingLink.config(from: URL(string: "pocketfold://add?host=a.ts.net&name=x")!)
            == .success(ServerConfig(host: "a.ts.net")!))
    }

    @Test func infoDecodesWithAndWithoutAName() throws {
        let client = APIClient(config: config)
        #expect(try client.decode(Info.self, from: Data(#"{"name":"linuxbox","version":"0.1.3"}"#.utf8)) == Info(name: "linuxbox", version: "0.1.3"))
        #expect(try client.decode(Info.self, from: Data(#"{"name":null,"version":"0.1.3"}"#.utf8)).name == nil)
    }
}

/// The header's link state over every computer.
struct LinkSummaryTests {
    @Test func oneComputerReadsAsBefore() {
        #expect(LinkSummary([.live]).label == "LINK")
        #expect(LinkSummary([.connecting]).label == "…")
        #expect(LinkSummary([.offline]).label == "OFFLINE")
        #expect(LinkSummary([]).label == "…")
    }

    @Test func severalComputers() {
        #expect(LinkSummary([.live, .live, .live]).label == "LINK")
        #expect(LinkSummary([.live, .offline, .live]).label == "LINK 2/3")
        #expect(LinkSummary([.live, .connecting]).label == "LINK 1/2")
        #expect(LinkSummary([.connecting, .offline]).label == "…")
        #expect(LinkSummary([.offline, .offline]).label == "OFFLINE")
        #expect(LinkSummary([.live, .offline]).anyLive && !LinkSummary([.offline]).anyLive)
        #expect(LinkSummary([.live, .offline]).accessibilityText == "1 of 2 computers connected")
    }
}

struct HostNameTests {
    @Test func ipAddressesStayWhole() {
        #expect(ServerConfig.name(of: "linuxbox.tail1234.ts.net") == "linuxbox")
        #expect(ServerConfig.name(of: "100.64.0.7") == "100.64.0.7")
        #expect(ServerConfig.name(of: "127.0.0.1:8743") == "127.0.0.1:8743")
        #expect(ServerConfig.name(of: "192.168.1.20:80") == "192.168.1.20:80")
        #expect(ServerConfig.name(of: "mybox") == "mybox")
        #expect(ServerConfig.name(of: "mybox:8080") == "mybox:8080")
        #expect(ServerConfig.name(of: "1.2.3.4.example.com") == "1")
        #expect(ServerConfig.name(of: "300.1.1.1") == "300")
        #expect(ServerConfig(host: "100.64.0.7")!.shortName == "100.64.0.7")
        #expect(ServerConfig(host: "127.0.0.1:8743")!.shortName == "demo")
        #expect(PocketError.unreachable(nil).explanation(host: "127.0.0.1:8743").title == "Can't reach 127.0.0.1:8743.")
        #expect(PocketError.unreachable(nil).explanation(host: "linuxbox.tail1234.ts.net").title == "Can't reach linuxbox.")
    }
}

/// With more than one computer, each action reaches the right one and the lists add up.
@MainActor
struct HostRoutingTests {
    private let linuxbox = ServerConfig(host: "linuxbox.ts.net")!
    private let mybox = ServerConfig(host: "mybox.ts.net")!
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func agent(_ host: ServerConfig, _ id: String, _ status: AgentStatus, project: String = "p",
                       minutesAgo: Double = 0) -> Agent {
        Agent(id: id, title: id, project: project, status: status,
              lastActivity: t0.addingTimeInterval(-minutesAgo * 60), hasTranscript: true)
            .scoped(to: host.host)
    }

    @Test func sameBackendIDOnTwoComputersStaysApart() {
        let app = AppModel(hosts: [linuxbox, mybox])
        app.didStart(agent(linuxbox, "term_1", .blocked))
        app.didStart(agent(mybox, "term_1", .idle))
        #expect(app.agents.count == 2)
        #expect(app.agent("linuxbox.ts.net/term_1")?.status == .blocked)
        #expect(app.agent("mybox.ts.net/term_1")?.status == .idle)
        #expect(app.client(for: "mybox.ts.net/term_1")?.config == mybox)
        #expect(app.client(for: "linuxbox.ts.net/q7")?.config == linuxbox)
        #expect(app.client(for: "term_1") == nil)
        #expect(app.waiting.map(\.id) == ["linuxbox.ts.net/term_1"])
        app.didClose("mybox.ts.net/term_1")
        #expect(app.agents.map(\.id) == ["linuxbox.ts.net/term_1"])
    }

    @Test func oneListAcrossComputersAndAnswerNextByLongestWait() {
        let app = AppModel(hosts: [linuxbox, mybox])
        app.didStart(agent(linuxbox, "s-wait", .blocked, minutesAgo: 2))
        app.didStart(agent(mybox, "m-wait", .blocked, minutesAgo: 9))
        app.didStart(agent(linuxbox, "s-work", .working, minutesAgo: 1))
        app.didStart(agent(mybox, "m-ready", .idle, minutesAgo: 3))
        app.didStart(agent(linuxbox, "s-ready", .idle, minutesAgo: 5))
        #expect(app.sections.map(\.group) == [.waiting, .working, .ready])
        #expect(app.waiting.map(\.id) == ["mybox.ts.net/m-wait", "linuxbox.ts.net/s-wait"])
        #expect(app.sections[2].agents.map(\.id) == ["mybox.ts.net/m-ready", "linuxbox.ts.net/s-ready"])
        // An explicit wait time across computers wins over activity.
        let merged = HomeSections.build(app.agents, waitingSince: [
            "linuxbox.ts.net/s-wait": t0.addingTimeInterval(-3600), "mybox.ts.net/m-wait": t0])
        #expect(merged[0].agents.map(\.id) == ["linuxbox.ts.net/s-wait", "mybox.ts.net/m-wait"])
        app.splitLayout = true
        app.answerNext()
        #expect(app.path == [.answer("mybox.ts.net/m-wait")])
        app.didAnswer("mybox.ts.net/m-wait")
        #expect(app.path == [.answer("linuxbox.ts.net/s-wait")])
    }

    @Test func labelsOnlyWithTwoOrMore() {
        let one = AppModel(hosts: [linuxbox])
        one.didStart(agent(linuxbox, "a", .idle))
        #expect(one.computerLabel("linuxbox.ts.net/a") == nil && !one.labelsComputers)
        #expect(one.singleHost?.config == linuxbox)
        let two = AppModel(hosts: [linuxbox, mybox])
        #expect(two.computerLabel("linuxbox.ts.net/a") == "linuxbox" && two.computerLabel("mybox.ts.net/q1") == "mybox")
        #expect(two.singleHost == nil && two.stats == nil)
    }

    @Test func sameProjectOnTwoComputersIsTwoMembers() {
        let app = AppModel(hosts: [linuxbox, mybox])
        app.didStart(agent(linuxbox, "a", .blocked, project: "pocketfold"))
        app.didStart(agent(mybox, "a", .working, project: "pocketfold"))
        let party = app.party(now: t0)
        #expect(party.count == 2)
        #expect(party.map(\.title) == ["pocketfold · linuxbox", "pocketfold · mybox"])
        #expect(party.map(\.host) == ["linuxbox.ts.net", "mybox.ts.net"])
        #expect(party[0].level == nil && party[0].share == nil)  // no stats loaded: `—`, never another computer's
    }

    @Test func oneComputerLooksLikeBefore() {
        let app = AppModel(hosts: [linuxbox])
        #expect(app.linkSummary.label == "…" && !app.hasLoaded && app.firstFailure == nil)
        #expect(!app.allOffline && app.offlineHosts.isEmpty)
        #expect(AppModel(hosts: []).linkSummary.label == "…")
    }
}

/// "Can't be reached" waits out a short grace period, so one dropped stream doesn't flash it.
@Suite struct OutageTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func liveIsNeverDown() {
        var o = Outage()
        o.update(.live, now: t0)
        #expect(!o.isDown(now: t0.addingTimeInterval(60)) && o.remaining(now: t0) == nil)
    }

    @Test func oneDroppedReconnectStaysQuiet() {
        var o = Outage()
        o.update(.offline, now: t0)
        o.update(.connecting, now: t0.addingTimeInterval(1))
        #expect(!o.isDown(now: t0.addingTimeInterval(2)))
        o.update(.live, now: t0.addingTimeInterval(2))
        #expect(!o.isDown(now: t0.addingTimeInterval(30)))
    }

    @Test func downAfterTheGracePeriodThroughRetries() {
        var o = Outage()
        o.update(.offline, now: t0)
        o.update(.connecting, now: t0.addingTimeInterval(1))
        o.update(.offline, now: t0.addingTimeInterval(3))  // the clock keeps its start
        #expect(o.remaining(now: t0.addingTimeInterval(3)) == Outage.grace - 3)
        #expect(!o.isDown(now: t0.addingTimeInterval(Outage.grace - 0.1)))
        #expect(o.isDown(now: t0.addingTimeInterval(Outage.grace)))
        o.update(.live, now: t0.addingTimeInterval(40))
        #expect(!o.isDown(now: t0.addingTimeInterval(41)))
    }

    @Test func connectingAloneIsNotDown() {
        var o = Outage()
        o.update(.connecting, now: t0)
        #expect(!o.isDown(now: t0.addingTimeInterval(60)))
    }

    @Test func backgroundStartsAfresh() {
        var o = Outage()
        o.update(.offline, now: t0)
        o.reset()
        #expect(!o.isDown(now: t0.addingTimeInterval(60)))
    }

    @Test func barText() {
        #expect(ComputerState.unreachable("macbook", lastUpdated: nil) == "macbook can't be reached")
        let line = ComputerState.unreachable("macbook", lastUpdated: t0)
        #expect(line.hasPrefix("macbook can't be reached · last updated "))
        #expect(line.hasSuffix(t0.formatted(date: .omitted, time: .shortened)))
        #expect(ComputerState.unreachableDetail == "You can read, but not send or answer until it's back.")
    }

    @Test @MainActor func nothingIsDownAtStart() {
        let app = AppModel(hosts: [ServerConfig(host: "linuxbox.ts.net")!, ServerConfig(host: "mybox.ts.net")!])
        #expect(app.unreachableHost(for: "linuxbox.ts.net/a") == nil)
        #expect(app.offlineHosts.isEmpty && !app.allOffline)
        #expect(app.hosts.allSatisfy { !app.isDimmed("\($0.config.host)/a") })
    }
}
