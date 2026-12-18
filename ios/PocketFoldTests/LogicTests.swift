import Foundation
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import PocketFold

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try Wire.decoder().decode(T.self, from: Data(json.utf8))
}

/// Fixtures live on a computer, as everything in the app does: ids are `mybox.ts.net/<id>`.
let testHost = ServerConfig(host: "mybox.ts.net")!
let testClient = APIClient(config: testHost)

/// An id on the test computer.
func h(_ id: String) -> String { HostID.make(testHost.host, id) }

/// Responses decode through the test computer's client, so their ids carry its host.
private func decode<T: Decodable & HostScoped>(_ type: T.Type, _ json: String) throws -> T {
    try testClient.decode(T.self, from: Data(json.utf8))
}

private func msg(_ id: String, _ body: MessageBody) -> Message {
    Message(id: id, timestamp: nil, body: body)
}

private func agent(_ id: String, _ status: AgentStatus, last: Date? = nil, transcript: Bool = true) -> Agent {
    Agent(id: h(id), title: id, project: "p", status: status, lastActivity: last, hasTranscript: transcript)
}

struct WireTests {
    @Test func decodesAgentsWithUnknownStatus() throws {
        let list = try decode(AgentList.self, """
            {"agents":[
              {"id":"a","title":"A","project":"p","status":"blocked","last_activity":"2026-10-31T13:58:00.123Z","has_transcript":true},
              {"id":"b","title":"B","project":"p","status":"sleeping","last_activity":null,"has_transcript":false}
            ]}
            """)
        #expect(list.agents[0].status == .blocked)
        #expect(list.agents[0].lastActivity != nil)
        #expect(list.agents[1].status == .unknown)
        #expect(list.agents[1].hasTranscript == false)
    }

    @Test func decodesMessageKinds() throws {
        let page = try decode(MessagePage.self, """
            {"messages":[
              {"id":"1","body":{"kind":"user_text","text":"hi"}},
              {"id":"2","timestamp":"2026-10-31T13:58:00Z","body":{"kind":"tool_call","tool":"Bash","summary":"ls"}},
              {"id":"3","body":{"kind":"tool_result","tool":"Bash","preview":"a\\nb","truncated":false,"is_error":true}},
              {"id":"4","body":{"kind":"compaction_divider"}},
              {"id":"5","body":{"kind":"something_new"}}
            ],"next_before":"0"}
            """)
        #expect(page.messages.map(\.body) == [
            .userText("hi"),
            .toolCall(tool: "Bash", summary: "ls"),
            .toolResult(tool: "Bash", preview: "a\nb", truncated: false, isError: true),
            .compactionDivider,
            .unknown,
        ])
        #expect(page.nextBefore == "0")
    }

    @Test func decodesCallIDsAndParsedPending() throws {
        let page = try decode(MessagePage.self, """
            {"messages":[
              {"id":"1","body":{"kind":"tool_call","tool":"Bash","summary":"ls","call_id":"toolu_1"}},
              {"id":"2","body":{"kind":"tool_result","tool":"Bash","preview":"a","truncated":false,"is_error":false,"call_id":null}}
            ],"next_before":null}
            """)
        #expect(page.messages[0].body == .toolCall(tool: "Bash", summary: "ls", callID: "toolu_1"))
        #expect(page.messages[1].body == .toolResult(tool: "Bash", preview: "a", truncated: false, isError: false))

        let parsed = try decode(Pending.self, """
            {"fingerprint":"f","screen":"s","options":[],"kind":"permission","tool":"Bash","subject":"cargo test\\n  --workspace"}
            """)
        #expect(parsed.kind == .permission)
        #expect(parsed.tool == "Bash")
        #expect(parsed.subject == "cargo test\n  --workspace")
        let old = try decode(Pending.self, #"{"fingerprint":"f","screen":"s","options":[],"kind":"later"}"#)
        #expect(old.kind == .unknown)
        #expect(old.tool == nil && old.subject == nil)
    }

    @Test func decodesPermissionModesAndStartedAgents() throws {
        let list = try decode(AgentList.self, """
            {"agents":[
              {"id":"a","title":"A","project":"p","status":"idle","permission_mode":"accept_edits","has_transcript":true},
              {"id":"b","title":"B","project":"p","status":"idle","permission_mode":"yolo","has_transcript":true},
              {"id":"c","title":"C","project":"p","status":"idle","has_transcript":true}
            ]}
            """)
        #expect(list.agents.map(\.permissionMode) == [.acceptEdits, .unknown, nil])
        #expect(list.agents[0].headerSubtitle == "p · accept edits mode")
        #expect(list.agents[1].headerSubtitle == "p · mode ?")
        #expect(list.agents[2].headerSubtitle == "p")

        let started = try decode(StartedAgent.self, """
            {"agent":{"id":"n","title":"N","project":"pocketfold","status":"idle","permission_mode":"manual","has_transcript":false},"prompt_sent":true}
            """)
        #expect(started.agent.permissionMode == .manual)
        #expect(started.promptSent)
        #expect(try decode(ProjectList.self, #"{"projects":[{"key":"pocketfold"}]}"#).projects == [Project(key: "pocketfold")])

        let body = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(StartAgentRequest(project: "pocketfold", prompt: nil))) as? [String: Any]
        #expect(body?["project"] as? String == "pocketfold")
    }

    @Test func decodesStreamEvents() throws {
        #expect(try decode(StreamEvent.self, #"{"type":"agents_changed"}"#) == .agentsChanged)
        #expect(try decode(StreamEvent.self, #"{"type":"status_changed","id":"a","status":"working"}"#)
            == .statusChanged(id: h("a"), status: .working))
        #expect(try decode(StreamEvent.self, #"{"type":"messages_appended","id":"a","after":null}"#)
            == .messagesAppended(id: h("a")))
        #expect(try decode(StreamEvent.self, #"{"type":"later"}"#) == .unknown)
    }

    @Test func encodesAnswersWithoutApprove() throws {
        let option = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(RespondRequest(fingerprint: "f", answer: .option(2)))) as? [String: Any]
        let action = option?["action"] as? [String: Any]
        #expect(option?["fingerprint"] as? String == "f")
        #expect(action?["choice"] as? String == "option")
        #expect(action?["number"] as? Int == 2)

        let dismiss = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(RespondRequest(fingerprint: "f", answer: .dismiss))) as? [String: Any]
        #expect((dismiss?["action"] as? [String: Any])?["choice"] as? String == "reject")
    }

    @Test func normalizesHosts() {
        #expect(ServerConfig(host: " https://Linuxbox.tail1234.ts.net/ ")?.host == "linuxbox.tail1234.ts.net")
        #expect(ServerConfig(host: "linuxbox.tail1234.ts.net")?.shortName == "linuxbox")
        #expect(ServerConfig(host: "127.0.0.1:8742")?.isLocal == true)
        #expect(ServerConfig(host: "127.0.0.1:8742")?.baseURL.absoluteString == "http://127.0.0.1:8742")
        #expect(ServerConfig(host: "linuxbox.ts.net")?.streamURL.absoluteString == "wss://linuxbox.ts.net/v0/stream")
        #expect(ServerConfig(host: "") == nil)
        #expect(ServerConfig(host: "a/b") == nil)
    }
}

struct ChatItemTests {
    @Test func mergesCallsAndResultsIntoBlocks() {
        let items = ChatItems.build([
            msg("1", .userText("run")),
            msg("2", .toolCall(tool: "Bash", summary: "cargo test")),
            msg("3", .toolResult(tool: "Bash", preview: "\n  FAILED 1\nmore", truncated: true, isError: true)),
            msg("4", .toolCall(tool: "Read", summary: "x.rs")),
            msg("5", .assistantText("fixed")),
        ])
        #expect(items.map(\.id) == ["1", "2", "5"])
        guard case .tools(_, let rows) = items[1] else { Issue.record("no block"); return }
        #expect(rows.count == 2)
        #expect(rows[0].resultID == "3")
        #expect(rows[0].isError)
        #expect(rows[0].previewLine == "FAILED 1")
        #expect(rows[1].hasResult == false)
    }

    @Test func pairsParallelCallsByTool() {
        let items = ChatItems.build([
            msg("c1", .toolCall(tool: "Bash", summary: "one")),
            msg("c2", .toolCall(tool: "Read", summary: "file")),
            msg("c3", .toolCall(tool: "Bash", summary: "two")),
            msg("r1", .toolResult(tool: "Read", preview: "file text", truncated: false, isError: false)),
            msg("r2", .toolResult(tool: "Bash", preview: "out one", truncated: false, isError: false)),
            msg("r3", .toolResult(tool: "Bash", preview: "out two", truncated: false, isError: false)),
        ])
        guard case .tools(_, let rows) = items[0] else { Issue.record("no block"); return }
        #expect(rows.map(\.resultID) == ["r2", "r1", "r3"])
    }

    @Test func pairsByCallIDWhenPresent() {
        let items = ChatItems.build([
            msg("c1", .toolCall(tool: "Bash", summary: "one", callID: "a")),
            msg("c2", .toolCall(tool: "Bash", summary: "two", callID: "b")),
            msg("r2", .toolResult(tool: "Bash", preview: "out two", truncated: false, isError: false, callID: "b")),
            msg("r1", .toolResult(tool: "Bash", preview: "out one", truncated: false, isError: false, callID: "a")),
            msg("r0", .toolResult(tool: "Bash", preview: "older", truncated: false, isError: false, callID: "z")),
        ])
        guard case .tools(_, let rows) = items[0] else { Issue.record("no block"); return }
        #expect(rows.map(\.resultID) == ["r1", "r2", "r0"])
        #expect(rows[2].summary == "")
    }

    @Test func fillsResultsAfterTextInterrupts() {
        let items = ChatItems.build([
            msg("c1", .toolCall(tool: "Bash", summary: "sleep")),
            msg("t", .assistantText("waiting")),
            msg("r1", .toolResult(tool: "Bash", preview: "done", truncated: false, isError: false)),
        ])
        guard case .tools(_, let rows) = items[0] else { Issue.record("no block"); return }
        #expect(rows[0].resultID == "r1")
        #expect(items.count == 2)
    }

    @Test func keepsOrphanResults() {
        let items = ChatItems.build([
            msg("r0", .toolResult(tool: "Bash", preview: "old", truncated: false, isError: false)),
        ])
        guard case .tools(_, let rows) = items[0] else { Issue.record("no block"); return }
        #expect(rows[0].summary == "")
        #expect(rows[0].resultID == "r0")
    }

    @Test func collapsesLongBlocks() {
        let rows = (0..<8).map { ToolRow(id: "\($0)", tool: "Bash", summary: "") }
        let collapsed = ChatItems.visibleRows(rows, expanded: false)
        #expect(collapsed.head.map(\.id) == ["0", "1"])
        #expect(collapsed.hidden == 5)
        #expect(collapsed.tail.map(\.id) == ["7"])
        #expect(ChatItems.visibleRows(rows, expanded: true).head.count == 8)
        #expect(ChatItems.visibleRows(Array(rows.prefix(5)), expanded: false).hidden == 0)
    }
}

struct HomeTests {
    @Test func ordersGroupsAndMembers() {
        let t0 = Date(timeIntervalSince1970: 1000)
        let sections = HomeSections.build(
            [
                agent("ready-old", .idle, last: t0),
                agent("ready-new", .done, last: t0.addingTimeInterval(60)),
                agent("waiting-late", .blocked),
                agent("working", .working),
                agent("waiting-early", .blocked),
                agent("nohistory", .idle, transcript: false),
                agent("mystery", .unknown),
            ],
            waitingSince: [h("waiting-late"): t0.addingTimeInterval(10), h("waiting-early"): t0])
        #expect(sections.map(\.group) == [.waiting, .working, .ready, .other])
        #expect(sections[0].agents.map(\.id) == [h("waiting-early"), h("waiting-late")])
        #expect(sections[2].agents.map(\.id) == [h("ready-new"), h("ready-old")])
        #expect(Set(sections[3].agents.map(\.id)) == [h("nohistory"), h("mystery")])
    }

    @Test func formatsAges() {
        let now = Date(timeIntervalSince1970: 100_000)
        #expect(Age.short(since: now.addingTimeInterval(-30), now: now) == "now")
        #expect(Age.short(since: now.addingTimeInterval(-300), now: now) == "5m")
        #expect(Age.short(since: now.addingTimeInterval(-7200), now: now) == "2h")
        #expect(Age.short(since: now.addingTimeInterval(-200_000), now: now) == "2d")
        #expect(Age.short(since: nil, now: now) == "—")
    }

    @Test func summarizesPendingScreens() {
        let screen = """
            Bash command

              cargo test --workspace
              Run all workspace tests

            Do you want to proceed?
            ❯ 1. Yes
              2. Yes, and don't ask again for cargo test commands
              3. No, and tell Claude what to do differently (esc)
            """
        #expect(PendingSummary.lines(screen) == ["Bash command", "cargo test --workspace", "Run all workspace tests"])
        #expect(PendingSummary.headline(screen) == "Bash command")
    }

    @Test func readsTheQuestionAboveOptionsNotScrollback() {
        let screen = """
            ✻ Brewed for 7s · done 8:13 AM

            ❯ create the file /tmp/pocket-test.txt
              Read 1 file (ctrl+o to expand)

            ● I created /tmp/pocket-test.txt.

            ────────────────────────────────
             ☐ Colour

            Which colour do you like?

            ❯ 1. Red
              2. Blue
              5. Type something.
              6. Chat about this
            """
        #expect(PendingSummary.lines(screen) == ["☐ Colour", "Which colour do you like?"])
        #expect(PendingSummary.needsTyping("Type something."))
        #expect(PendingSummary.needsTyping("Chat about this"))
        #expect(!PendingSummary.needsTyping("Yes"))
    }

    @Test func prefersParsedPendingFields() {
        let screen = "Bash command\n\n  ls\n\n❯ 1. Yes\n  2. No"
        var pending = Pending(fingerprint: "f", screen: screen, options: [])
        #expect(PendingSummary.headline(pending) == "Bash command")
        #expect(PendingSummary.request(pending).label == "Bash command")
        #expect(PendingSummary.request(pending).lines == ["ls"])

        pending.kind = .permission
        pending.tool = "Bash"
        pending.subject = "cargo test \\\n  --workspace\n"
        #expect(PendingSummary.headline(pending) == "wants Bash")
        #expect(PendingSummary.request(pending).label == "Bash wants permission")
        #expect(PendingSummary.request(pending).lines == ["cargo test \\", "  --workspace"])

        pending.kind = .question
        pending.tool = nil
        pending.subject = "Which colour?"
        #expect(PendingSummary.headline(pending) == "asks you")
        #expect(PendingSummary.request(pending).label == "Question")
    }

    @Test func shortensToolLabels() {
        #expect(ToolRow(id: "1", tool: "AskUserQuestion", summary: "").label == "ASK")
        #expect(ToolRow(id: "1", tool: "Bash", summary: "").label == "BASH")
        #expect(ToolRow(id: "1", tool: "mcp__github__get_pr", summary: "").label == "MCP")
    }
}

struct CharacterTests {
    @Test func badgeLettersFollowTheWords() {
        #expect(BadgeStyle.letters("photo-reel") == "PR")
        #expect(BadgeStyle.letters("EventShop-api") == "ES")
        #expect(BadgeStyle.letters("pocketfold") == "PO")
        #expect(BadgeStyle.letters("Chores") == "CH")
        #expect(BadgeStyle.letters("kiln") == "KI")
        #expect(BadgeStyle.letters("tide_sheet") == "TS")
        #expect(BadgeStyle.letters("x") == "X")
        #expect(BadgeStyle.letters("--") == "?")
    }

    @Test func badgeColoursAreStableAndInRange() {
        // FNV-1a reference value: the colour must not change between launches or app versions.
        #expect(BadgeStyle.fnv1a("a") == 0xE40C292C)
        let names = ["photo-reel", "site-drafts", "EventShop-api", "Chores", "kiln", "pocketfold"]
        for name in names {
            let style = BadgeStyle(project: name)
            #expect((0..<8).contains(style.colorIndex))
            #expect(style == BadgeStyle(project: name))
        }
        #expect(BadgeStyle(project: "Chores").colorIndex == BadgeStyle(project: "chores").colorIndex)
    }

    @Test func tagsOnlyTheUnusualMode() {
        var a = agent("a", .idle), b = agent("b", .idle), c = agent("c", .idle)
        a.permissionMode = .auto
        b.permissionMode = .auto
        c.permissionMode = .manual
        #expect(HomeSections.usualMode([a, b, c]) == .auto)
        b.permissionMode = .manual
        a.permissionMode = .auto
        c.permissionMode = .unknown
        #expect(HomeSections.usualMode([a, b, c]) == .manual)  // a tie prefers the stricter mode
        #expect(HomeSections.usualMode([agent("d", .idle)]) == nil)
    }

    @Test func sheepFollowsTheMostUrgentState() {
        #expect(SheepMood(waiting: 1, working: 3) == .alert)
        #expect(SheepMood(waiting: 0, working: 2) == .walking)
        #expect(SheepMood(waiting: 0, working: 0) == .sleeping)
    }
}

struct ImageTests {
    private static let path = "/run/user/1000/pocketfold/uploads/3f9a.png"

    @Test func replacesUploadPathsWithChips() {
        #expect(ImageRefs.split("What is this? (Image: \(Self.path))") == ("What is this?", 1))
        #expect(ImageRefs.split("Image: \(Self.path)") == ("", 1))
        #expect(ImageRefs.split("two (Image: \(Self.path)) (Image: \(Self.path.replacingOccurrences(of: "png", with: "jpg")))") == ("two", 2))
        // Only paths in the upload folder: an image the user mentions elsewhere stays as typed.
        #expect(ImageRefs.split("see (Image: /home/you/shot.png)") == ("see (Image: /home/you/shot.png)", 0))
    }

    @Test func recognisesTheImageReadPrompt() {
        var pending = Pending(fingerprint: "f", screen: "", options: [])
        pending.kind = .permission
        pending.tool = "Read"
        pending.subject = Self.path
        #expect(PendingSummary.headline(pending) == "wants to read your image")
        #expect(PendingSummary.request(pending).lines == ["the image you sent"])
        pending.subject = "/etc/hosts"
        #expect(PendingSummary.headline(pending) == "wants Read")
    }

    @Test func encodesImagesOnlyWhenThereAreSome() throws {
        let plain = String(decoding: try JSONEncoder().encode(PromptRequest(text: "hi")), as: UTF8.self)
        #expect(!plain.contains("images"))
        let with = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(PromptRequest(text: "", images: ["a", "b"]))) as? [String: Any]
        #expect(with?["images"] as? [String] == ["a", "b"])
    }

    private static func image(width: Int, height: Int, as type: UTType) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.9, green: 0.3, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let out = NSMutableData()
        let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return out as Data
    }

    private static func size(_ data: Data) -> (Int, Int) {
        let source = CGImageSourceCreateWithData(data as CFData, nil)!
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as! [CFString: Any]
        return (props[kCGImagePropertyPixelWidth] as! Int, props[kCGImagePropertyPixelHeight] as! Int)
    }

    @Test func scalesDownAndKeepsScreenshotsPNG() throws {
        let prepared = try ImagePrep.prepare(Self.image(width: 3000, height: 1000, as: .png))
        #expect(prepared.contentType == "image/png")
        #expect(Self.size(prepared.data) == (2000, 667))
    }

    @Test func turnsOtherFormatsIntoJPEGWithoutUpscaling() throws {
        let prepared = try ImagePrep.prepare(Self.image(width: 800, height: 600, as: .tiff))
        #expect(prepared.contentType == "image/jpeg")
        #expect(Self.size(prepared.data) == (800, 600))
    }

    @Test func refusesWhatIsNotAnImage() {
        #expect(throws: ImagePrep.Failure.notAnImage) { try ImagePrep.prepare(Data("hello".utf8)) }
    }
}

/// How routes land in the phone stack and in the iPad's two columns.
@MainActor
struct NavigationTests {
    private func model(split: Bool, agents: [Agent] = []) -> AppModel {
        let app = AppModel(hosts: [testHost])
        app.path = []
        for a in agents { app.didStart(a) }
        app.path = []
        app.splitLayout = split
        return app
    }

    @Test func phonePushesFromTheList() {
        let app = model(split: false, agents: [agent("a", .idle), agent("b", .blocked)])
        app.open(app.agent(h("a"))!)
        app.open(app.agent(h("b"))!)
        #expect(app.path == [.session(h("a")), .answer(h("b"))])
        #expect(app.openAgentID == nil)
    }

    @Test func columnsReplaceTheRightColumn() {
        let app = model(split: true, agents: [agent("a", .idle), agent("b", .blocked)])
        app.open(app.agent(h("a"))!)
        #expect(app.path == [.session(h("a"))])
        #expect(app.openAgentID == h("a"))
        app.open(app.agent(h("b"))!)
        #expect(app.path == [.answer(h("b"))])
        #expect(app.openAgentID == h("b"))
        app.newSession()
        #expect(app.path == [.newSession])
        #expect(app.openAgentID == nil)
    }

    @Test func columnsPushWithinTheRightColumn() {
        let app = model(split: true, agents: [agent("b", .blocked)])
        app.answerNext()
        app.path.append(.session(h("b")))  // CHAT from the answer screen
        #expect(app.path == [.answer(h("b")), .session(h("b"))])
        #expect(app.openAgentID == h("b"))
        app.back()
        #expect(app.path == [.answer(h("b"))])
        app.back()
        app.back()
        #expect(app.path.isEmpty)
    }

    @Test func answeringMovesToTheNextWaitingInBothLayouts() {
        for split in [false, true] {
            let app = model(split: split, agents: [agent("x", .blocked), agent("y", .blocked)])
            app.answerNext()
            let first = app.waiting[0].id, second = app.waiting[1].id
            #expect(app.path == [.answer(first)])
            app.didAnswer(first)
            #expect(app.path == [.answer(second)])
            app.didAnswer(second)
            #expect(app.path.isEmpty)
        }
    }

    @Test func startAndCloseWorkInColumns() {
        let app = model(split: true)
        app.newSession()
        app.didStart(agent("n", .idle))
        #expect(app.path == [.session(h("n"))])
        #expect(app.openAgentID == h("n"))
        app.didClose(h("n"))
        #expect(app.path.isEmpty)
        #expect(app.agent(h("n")) == nil)
    }
}

/// The iPad overview: party order and state lines, what a tap opens, bars, medals, `—`.
struct OverviewTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func a(_ id: String, _ project: String, _ status: AgentStatus, minutesAgo: Double? = nil) -> Agent {
        Agent(id: h(id), title: id, project: project, status: status,
              lastActivity: minutesAgo.map { now.addingTimeInterval(-$0 * 60) }, hasTranscript: true)
    }

    private func stats(_ json: String = statsJSON) throws -> Stats {
        try testClient.decode(Stats.self, from: Data(json.utf8))
    }

    @Test func ordersWaitingThenWorkingThenLatest() {
        let agents = [
            a("r1", "quiet", .idle, minutesAgo: 5),
            a("w1", "busy", .working, minutesAgo: 30),
            a("b1", "late", .blocked, minutesAgo: 1),
            a("b2", "early", .blocked, minutesAgo: 9),
            a("r2", "older", .idle, minutesAgo: 50),
        ]
        let since = [h("b1"): now.addingTimeInterval(-60), h("b2"): now.addingTimeInterval(-600)]
        let party = Overview.party(agents, waitingSince: since, stats: nil, now: now)
        #expect(party.map(\.project) == ["early", "late", "busy", "quiet", "older"])
    }

    @Test func stateLines() {
        #expect(Overview.state([a("1", "p", .blocked), a("2", "p", .working)], now: now) == .waiting(1))
        #expect(Overview.state([a("1", "p", .working), a("2", "p", .working), a("3", "p", .idle)], now: now) == .working(2))
        #expect(Overview.state([a("1", "p", .idle, minutesAgo: 10), a("2", "p", .done)], now: now) == .ready(2))
        #expect(Overview.state([a("1", "p", .idle, minutesAgo: 4 * 1440 + 5)], now: now) == .resting(days: 4))
        #expect(Overview.state([a("1", "p", .unknown)], now: now) == .unknown(1))
        #expect(MemberState.resting(days: 4).text == "resting · 4d")
        #expect(MemberState.waiting(1).needsYou && !MemberState.working(1).needsYou)
    }

    @Test func tapOpensWaitingThenWorkingThenLatest() {
        let since = [h("b1"): now.addingTimeInterval(-60), h("b2"): now.addingTimeInterval(-600)]
        let waiting = [a("w", "p", .working, minutesAgo: 1), a("b1", "p", .blocked), a("b2", "p", .blocked)]
        #expect(Overview.target(waiting, waitingSince: since)?.id == h("b2"))
        let working = [a("r", "p", .idle, minutesAgo: 1), a("w1", "p", .working, minutesAgo: 20), a("w2", "p", .working, minutesAgo: 3)]
        #expect(Overview.target(working, waitingSince: [:])?.id == h("w2"))
        let ready = [a("r1", "p", .idle, minutesAgo: 20), a("r2", "p", .idle, minutesAgo: 3), a("r3", "p", .idle)]
        #expect(Overview.target(ready, waitingSince: [:])?.id == h("r2"))
        #expect(Overview.target([], waitingSince: [:]) == nil)
    }

    @Test @MainActor func tapSwitchesToMenuAndOpensTheSession() {
        let app = AppModel(hosts: [testHost])
        app.path = []
        app.didStart(a("w", "proj", .working))
        app.didStart(a("b", "proj", .blocked))
        app.path = []
        app.splitLayout = true
        app.showOverview = true
        app.openProject(app.party(now: .now).first { $0.project == "proj" }!)
        #expect(app.showOverview == false)
        #expect(app.path == [.answer(h("b"))])
        app.showOverview = false
    }

    @Test func dashesWithoutStats() {
        let party = Overview.party([a("1", "p", .idle)], waitingSince: [:], stats: nil, now: now)
        #expect(party[0].level == nil && party[0].activity == nil && party[0].share == nil && party[0].moves == nil)
        let h = Herder(nil)
        #expect(h.sessions == nil && h.answers == nil && h.since == nil)
        #expect(StatFormat.count(nil) == "—")
        #expect(StatFormat.percent(nil) == "—")
        #expect(StatFormat.duration(ms: nil) == "—")
        #expect(StatFormat.day(nil, timeZone: nil) == "—")
        #expect(Medal.allCases.allSatisfy { !$0.earned(nil) })
    }

    @Test func numbersFromStats() throws {
        let s = try stats()
        let agents = [a("1", "pocketfold", .working), a("2", "Event-Shop", .idle), a("3", "unknown-here", .idle)]
        let party = Overview.party(agents, waitingSince: [:], stats: s, now: now)
        let hp = try #require(party.first { $0.project == "pocketfold" })
        #expect(hp.level == 14)
        #expect(hp.activity == 0.25)           // 100 today against a best day of 400
        #expect(hp.share == 0.8)               // 100 of the 125 calls today
        #expect(hp.moves == [Move(label: "BASH", count: 900), Move(label: "EDIT", count: 500),
                             Move(label: "READ", count: 300), Move(label: "MCP", count: 20)])
        let es = try #require(party.first { $0.project == "Event-Shop" })
        #expect(es.activity == 0)              // no best day yet
        #expect(es.share == 0.2)
        // A project with a session but nothing in stats: dashes, not zeros.
        let other = try #require(party.first { $0.project == "unknown-here" })
        #expect(other.level == nil && other.share == nil)

        let h = Herder(s)
        #expect(h.sessions == 17 && h.toolCalls == 2230 && h.answers == 61 && h.photos == 0)
        #expect(StatFormat.duration(ms: h.quickestAnswerMs) == "8.4s")
        #expect(StatFormat.day(h.since, timeZone: s.timeZone) == "2026-10-25")
    }

    @Test func movesGroupByLabel() {
        let m = Overview.moves(["Edit": 3, "MultiEdit": 4, "Read": 5, "Bash": 1, "Grep": 1, "Write": 0])
        #expect(m == [Move(label: "EDIT", count: 7), Move(label: "READ", count: 5),
                      Move(label: "BASH", count: 1), Move(label: "GREP", count: 1)])
    }

    @Test func medalRules() throws {
        let s = try stats()
        let earned = Set(Medal.allCases.filter { $0.earned(s) })
        // answers 61, quickest 8.4 s, closed 5, night hour in week, Bash 140 in a day, 5 at once, 130 min.
        #expect(earned == [.firstAnswer, .quickDraw, .cleanSweep, .nightOwl, .centurion, .shepherd, .marathon])
        #expect(!Medal.snapshot.earned(s))     // no photos yet
        let quiet = try stats(Self.statsJSON
            .replacingOccurrences(of: "\"count\": 140", with: "\"count\": 99")
            .replacingOccurrences(of: "\"minutes\": 130", with: "\"minutes\": 119")
            .replacingOccurrences(of: "\"closed\": 5", with: "\"closed\": 4")
            .replacingOccurrences(of: "\"count\": 5", with: "\"count\": 4")
            .replacingOccurrences(of: "\"quickest_answer_ms\": 8400", with: "\"quickest_answer_ms\": 10001")
            .replacingOccurrences(of: "[3, 0, 0, 0, 0,", with: "[0, 0, 0, 0, 7,"))
        let left = Set(Medal.allCases.filter { $0.earned(quiet) })
        #expect(left == [.firstAnswer])
    }

    @Test func decodesStatsWithAndWithoutOptionals() throws {
        let s = try stats()
        #expect(s.timeZone == "Europe/Amsterdam")
        #expect(s.sessions[0].intervals[1].kind == .waiting && s.sessions[0].intervals[1].end == nil)
        // Optional fields and records left out, plus unknown fields and interval kinds: still decodes.
        let minimal = try stats("""
            {"generated_at":"2026-11-15T09:30:00Z","time_zone":"Europe/Amsterdam","today":"2026-11-15",
             "observed_since":"2026-11-15T08:00:00Z","something_new":1,
             "projects":[{"project":"p","today":{"tool_calls":{},"hourly":[],"worked_minutes":0,"waited_minutes":0,"prompts":0},
                          "all_time":{"sessions":1,"tool_calls":0,"tools":{}}}],
             "sessions":[{"project":"p","intervals":[{"kind":"thinking","start":"2026-11-15T09:00:00Z"}]}],
             "week":{"days":[],"hourly":[]},
             "phone":{"today":{"prompts":0,"answers":0,"images":0,"started":0,"closed":0},
                      "all_time":{"prompts":0,"answers":0,"images":0,"started":0,"closed":0}},
             "records":{}}
            """)
        #expect(minimal.dataSince == nil && minimal.records.longestTurn == nil)
        #expect(minimal.sessions[0].intervals[0].kind == .unknown)
        #expect(Medal.allCases.allSatisfy { !$0.earned(minimal) })
        // A shape this app doesn't know fails to decode, which the app treats as no stats.
        #expect(throws: (any Error).self) { try stats(#"{"projects":"nope"}"#) }
    }

    @Test func showsTheWorktree() {
        var agent = a("1", "Event-Shop", .idle)
        #expect(agent.place == "Event-Shop")
        agent.worktree = "cart-fix"
        #expect(agent.place == "Event-Shop/cart-fix")
        #expect(agent.headerSubtitle == "Event-Shop/cart-fix")
    }

    static let statsJSON = """
        {"generated_at":"2026-11-15T09:30:00Z","time_zone":"Europe/Amsterdam","today":"2026-11-15",
         "data_since":"2026-10-25T12:39:03Z","observed_since":"2026-11-15T08:00:00Z",
         "projects":[
          {"project":"pocketfold",
           "today":{"tool_calls":{"Bash":60,"Edit":30,"Read":10},"hourly":[0,0,0,0,0,0,0,0,40,60],"worked_minutes":83,"waited_minutes":6,"prompts":9},
           "all_time":{"sessions":14,"tool_calls":2210,"tools":{"Bash":900,"Edit":400,"MultiEdit":100,"Read":300,"mcp__a__b":20},
                       "best_day":{"date":"2026-11-10","tool_calls":400},
                       "first_activity":"2026-11-01T10:02:11Z","last_activity":"2026-11-15T09:20:01Z"}},
          {"project":"Event-Shop",
           "today":{"tool_calls":{"Read":25},"hourly":[],"worked_minutes":10,"waited_minutes":0,"prompts":1},
           "all_time":{"sessions":3,"tool_calls":20,"tools":{"Read":20},"best_day":null}}],
         "sessions":[{"project":"pocketfold","agent":"term_1","session_id":"75e0",
           "intervals":[{"kind":"working","start":"2026-11-15T08:00:00Z","end":"2026-11-15T09:00:00Z"},
                        {"kind":"waiting","start":"2026-11-15T09:00:00Z","end":null}]}],
         "week":{"days":["2026-11-15"],"hourly":[[3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]]},
         "phone":{"today":{"prompts":3,"answers":5,"images":0,"started":1,"closed":0,"quickest_answer_ms":9000},
                  "all_time":{"prompts":40,"answers":61,"images":0,"started":6,"closed": 5,"quickest_answer_ms": 8400},
                  "first_answer_at":"2026-11-15T08:10:00Z"},
         "records":{"busiest_day":{"date":"2026-11-10","tool_calls":980},
                    "most_of_one_tool":{"date":"2026-11-10","tool":"Bash","count": 140},
                    "longest_turn":{"date":"2026-11-12","minutes": 130},
                    "most_working_at_once":{"at":"2026-11-12T10:00:00Z","count": 5}}}
        """
}

/// Tower and Timeline: which overviews, sheep, strips, the axis and lanes, mix, heat, totals.
struct BoardTests {
    private func stats(_ json: String = OverviewTests.statsJSON) throws -> Stats {
        try testClient.decode(Stats.self, from: Data(json.utf8))
    }

    private func date(_ s: String) -> Date { Wire.parseDate(s)! }

    @Test func overviewChoices() {
        #expect(OverviewKind.list(nil) == [.party])
        #expect(OverviewKind.list("") == [.party])
        #expect(OverviewKind.list("nonsense") == [.party])
        #expect(OverviewKind.list("timeline,party") == [.party, .timeline])
        #expect(OverviewKind.list("tower, tower,radio") == [.tower])
    }

    @Test func sheepAndStrips() {
        let agent = { (s: AgentStatus) in Agent(id: "1", title: "t", project: "p", status: s, lastActivity: nil, hasTranscript: true) }
        #expect(Tower.mood(agent(.blocked)) == .alert)
        #expect(Tower.mood(agent(.working)) == .walking)
        #expect(Tower.mood(agent(.idle)) == .sleeping && Tower.mood(agent(.unknown)) == .sleeping)
        let strip = Tower.strip([0, 5, 10], peak: 20)
        #expect(strip?.count == 24 && strip?[2] == 0.5 && strip?[23] == 0)
        #expect(Tower.strip(nil, peak: 20) == nil)
        #expect(Tower.strip([3], peak: 0)?[0] == 0)
    }

    @Test func totalsAndRecords() throws {
        let s = try stats()
        let t = TodayTotals(s)
        #expect(t.toolCalls == 125 && t.workedMinutes == 93 && t.waitedMinutes == 6 && t.prompts == 10)
        #expect(t.answers == 5 && t.quickestAnswerMs == 9000 && t.sessionsWorked == 1 && t.waits == 1)
        #expect(TodayTotals(nil) == TodayTotals(nil) && TodayTotals(nil).toolCalls == nil)
        let lines = Records.lines(s)
        #expect(lines.map(\.value) == ["980", "BASH 140", "2h 10m", "5"])
        #expect(lines[3].date == "2026-11-12")
        // Empty: one dash, no date.
        #expect(Records.lines(nil).allSatisfy { $0.value == "—" && $0.date == nil })
        #expect(StatFormat.minutes(38) == "38m" && StatFormat.minutes(312) == "5h 12m" && StatFormat.minutes(nil) == "—")
    }

    @Test func axisStartsAtTheFirstActivityAndEndsAfterNow() throws {
        let s = try stats()   // first interval 08:00Z = 09:00 Amsterdam
        let now = date("2026-11-15T10:32:00Z")   // 11:32 in Amsterdam
        let axis = Timeline.axis(s, now: now)
        #expect(axis.start == date("2026-11-15T08:00:00Z"))
        #expect(axis.end == date("2026-11-15T11:00:00Z"))
        #expect(axis.hours == [9, 10, 11])
        #expect(axis.x(date("2026-11-15T09:30:00Z")) == 0.5)
        #expect(axis.x(date("2026-11-14T09:30:00Z")) == 0)
        // Without activity: three hours up to the end of this hour.
        let quiet = Timeline.axis(nil, now: now)
        #expect(quiet.hours == [9, 10, 11])
        // Just after midnight: not into yesterday.
        let early = Timeline.axis(nil, now: date("2026-11-14T23:20:00Z"))   // 00:20 in Amsterdam
        #expect(early.hours == [0])
    }

    @Test func lanesPaintRedOnlyForAWaitHappeningNow() throws {
        let s = try stats()
        let now = date("2026-11-15T10:00:00Z")
        let axis = Timeline.axis(s, now: now)
        let blocked = Agent(id: h("term_1"), title: "Fix login", project: "pocketfold", status: .blocked, lastActivity: nil, hasTranscript: true)
        let lanes = Timeline.lanes(s, agents: [blocked], axis: axis, now: now)
        #expect(lanes.count == 1 && lanes[0].title == "Fix login" && lanes[0].agentID == h("term_1"))
        #expect(lanes[0].segments.map(\.kind) == [.working, .needsYouNow])
        // The same open wait on a session that isn't blocked any more: hatched, not red.
        var moved = blocked
        moved.status = .working
        #expect(Timeline.lanes(s, agents: [moved], axis: axis, now: now)[0].segments.map(\.kind) == [.working, .waited])
        // Closed session: muted title, no tap.
        let closed = Timeline.lanes(s, agents: [], axis: axis, now: now)[0]
        #expect(closed.title == "pocketfold · closed" && closed.agentID == nil)
        #expect(Timeline.lanes(nil, agents: [blocked], axis: axis, now: now).isEmpty)
    }

    @Test func toolMixAndHeat() throws {
        let s = try stats()
        let mix = try #require(Timeline.toolMix(s))
        #expect(mix.map(\.label) == ["BASH", "READ", "EDIT"])   // 60, 35, 30 of 125
        #expect(mix[0].share == 0.48)
        #expect(Timeline.toolMix(nil) == nil)
        let heat = try #require(Timeline.heat(s))
        #expect(heat.count == 1 && heat[0].day == "SUN" && heat[0].levels[0] == 1 && heat[0].levels.count == 24)
    }
}

/// Settings ▸ Overview and the header switch's positions.
@MainActor
struct SwitchTests {
    @Test func tickingKeepsTheOrderAndAtLeastOne() {
        #expect(OverviewKind.toggled([.party], .party, on: false) == [.party])
        #expect(OverviewKind.toggled([.party], .timeline, on: true) == [.party, .timeline])
        #expect(OverviewKind.toggled([.timeline, .party], .tower, on: true) == [.party, .tower, .timeline])
        #expect(OverviewKind.toggled([.party, .tower], .party, on: false) == [.tower])
        #expect(OverviewKind.toggled([.tower], .tower, on: true) == [.tower])
    }

    @Test func stepsAlongTheStopsAndFallsBackToMenu() {
        let app = AppModel(hosts: [testHost])
        defer { app.overviews = [.party]; app.overviewStop = nil }
        app.overviews = [.party]
        app.overviewStop = nil
        #expect(app.stops == [nil, .party])
        app.showOverview = true
        #expect(app.overviewStop == .party)

        app.setOverview(.timeline, on: true)
        app.setOverview(.tower, on: true)
        #expect(app.stops == [nil, .party, .tower, .timeline])
        app.overviewStop = nil
        app.step(+1)
        #expect(app.overviewStop == .party)
        app.step(+1); app.step(+1); app.step(+1)
        #expect(app.overviewStop == .timeline)
        app.step(-1)
        #expect(app.overviewStop == .tower)
        // Unticking the overview on screen goes back to MENU.
        app.setOverview(.tower, on: false)
        #expect(app.overviewStop == nil && app.stops == [nil, .party, .timeline])
        app.step(-3)
        #expect(app.overviewStop == nil)
        // Turning on with nothing chosen picks the first ticked overview.
        app.setOverview(.party, on: false)
        app.showOverview = true
        #expect(app.overviewStop == .timeline)
    }
}

/// Party on the phone: what differs from the iPad.
@MainActor
struct PhonePartyTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func a(_ id: String, _ status: AgentStatus) -> Agent {
        Agent(id: h(id), title: id, project: "p", status: status, lastActivity: now, hasTranscript: true)
    }

    @Test func tapPushesOnThePhoneAndKeepsParty() {
        let app = AppModel(hosts: [testHost])
        defer { app.showOverview = false; app.path = [] }
        app.path = []
        app.didStart(a("w", .working))
        app.didStart(a("b", .blocked))
        app.path = []
        app.splitLayout = false
        app.showOverview = true
        app.openProject(app.party(now: .now).first { $0.project == "p" }!)
        #expect(app.showOverview == true)          // back returns to Party
        #expect(app.path == [.answer(h("b"))])
        app.answerNextFromOverview()
        #expect(app.showOverview == true)
        #expect(app.path == [.answer(h("b")), .answer(h("b"))])
    }

    @Test func cardStatusSaysWhatIsAskedAndHowLong() {
        let waiting = Overview.party([a("b", .blocked), a("w", .working)], waitingSince: [:], stats: nil, now: now)[0]
        let pending = Pending(fingerprint: "f", screen: "", options: [], kind: .permission, tool: "Bash")
        let since = [h("b"): now.addingTimeInterval(-90)]
        #expect(Overview.phoneStatus(waiting, pendings: [h("b"): pending], waitingSince: since, now: now) == "wants Bash · 1m")
        #expect(Overview.phoneStatus(waiting, pendings: [:], waitingSince: [:], now: now) == "needs you")
        let working = Overview.party([a("w", .working)], waitingSince: [:], stats: nil, now: now)[0]
        #expect(Overview.phoneStatus(working, pendings: [:], waitingSince: [:], now: now) == "1 working")
    }

    @Test func badgeMarksAndShortCounts() {
        #expect(MemberState.waiting(1).mark == "!" && MemberState.working(2).mark == "…")
        #expect(MemberState.ready(1).mark == "z" && MemberState.resting(days: 3).mark == "-" && MemberState.unknown(1).mark == "-")
        #expect(StatFormat.compact(nil) == "—")
        #expect(StatFormat.compact(107) == "107")
        #expect(StatFormat.compact(9_870) == "9.8k")
        #expect(StatFormat.compact(13_658) == "13.6k")
        #expect(StatFormat.compact(2_000) == "2k")
        #expect(StatFormat.compact(136_400) == "136k")
    }
}

/// Tower's pen: every session is a sheep or counted in +N, and the pen never grows past two rows.
struct PenTests {
    @Test func flockFitsTwoRowsAndCountsTheRest() {
        #expect(Tower.flock(1) == (1, 0))
        #expect(Tower.flock(6) == (6, 0))
        #expect(Tower.flock(8) == (8, 0))
        #expect(Tower.flock(9) == (7, 2))
        #expect(Tower.flock(12) == (7, 5))
        #expect(Tower.flock(0) == (0, 0))
        for n in 0...40 {
            let f = Tower.flock(n)
            #expect(f.sheep + f.more == n)
            #expect(f.sheep + (f.more > 0 ? 1 : 0) <= Tower.penColumns * Tower.penRows)
        }
    }
}

/// Quests: provisional decoding, grouping into boxes, member lines, membership, the form's rules.
struct QuestTests {
    private func agent(_ id: String, _ status: AgentStatus, quest: String? = nil, role: String? = nil) -> Agent {
        var a = Agent(id: h(id), title: id, project: "pocketfold", status: status, lastActivity: nil, hasTranscript: true)
        a.quest = quest.map { AgentQuest(id: h($0)) }
        a.role = role.map { AgentRole(name: $0) }
        return a
    }

    private func quest(_ id: String = "q1", stage: QuestStage? = .underway, roles: [QuestRole]) -> Quest {
        Quest(id: h(id), project: "pocketfold", goal: "Party on iPhone", stage: stage, roles: roles)
    }

    private let party = [
        QuestRole(name: "STRATEGIST", leads: true, agent: h("lead")),
        QuestRole(name: "BUILDER", agent: h("build")),
        QuestRole(name: "REVIEWER"),
    ]

    @Test func decodesTheQuestAPI() throws {
        let list = try testClient.decode(QuestList.self, from: Data("""
            {"quests":[
              {"id":"q1","project":"pocketfold","goal":"Party on iPhone","stage":"brief","line":"drafting",
               "created_at":"2026-11-16T08:40:00Z","brief_agreed_at":null,"closed_at":null,
               "roles":[{"name":"STRATEGIST","summary":"Leads.","leads":true,"state":"live","agent":"term_1"},
                        {"name":"BUILDER","summary":"Builds.","leads":false,"state":"not_started","agent":null}],
               "stats":{"tool_calls":84,"worked_minutes":27,"waited_minutes":2},
               "something_new":true},
              {"id":"q2","project":"p","goal":"g","stage":"scouting","created_at":"2026-11-15T08:00:00Z",
               "closed_at":"2026-11-15T09:00:00Z","roles":[{"name":"A","summary":"s","leads":true,"state":"gone"}],
               "stats":{"tool_calls":0,"worked_minutes":0,"waited_minutes":0}}
            ]}
            """.utf8))
        let q = list.quests[0]
        #expect(q.stage == .brief && q.line == "drafting" && q.isOpen && q.stats?.toolCalls == 84)
        #expect(q.party[0].isLeader && q.party[0].state == .live && q.party[1].state == .notStarted && q.party[1].agent == nil)
        #expect(list.quests[1].stage == .unknown && !list.quests[1].isOpen && list.quests[1].party[0].state == .gone)
        let agents = try testClient.decode(AgentList.self, from: Data("""
            {"agents":[{"id":"a","title":"t","project":"p","status":"working","has_transcript":true,
                        "quest":{"id":"q1","goal":"g","stage":"underway"},"role":{"name":"BUILDER","leads":false}},
                       {"id":"b","title":"t","project":"p","status":"idle","has_transcript":true}]}
            """.utf8))
        #expect(agents.agents[0].quest?.id == h("q1") && agents.agents[0].role?.name == "BUILDER")
        #expect(agents.agents[1].quest == nil)
        let started = try testClient.decode(StartedQuest.self, from: Data("""
            {"quest":{"id":"q3","project":"p","goal":"g","stage":"brief","created_at":"2026-11-16T08:40:00Z",
                      "roles":[],"stats":{"tool_calls":0,"worked_minutes":0,"waited_minutes":0}},
             "leader":{"id":"term_9","title":"t","project":"p","status":"working","has_transcript":false}}
            """.utf8))
        #expect(started.leader?.id == h("term_9"))
        #expect(try testClient.decode(StreamEvent.self, from: Data(#"{"type":"quests_changed"}"#.utf8)) == .questsChanged)
    }

    @Test func promptsToMembersSayDirectOnlyWhenAsked() throws {
        let plain = String(data: try JSONEncoder().encode(PromptRequest(text: "hi")), encoding: .utf8)!
        #expect(!plain.contains("direct"))
        let direct = String(data: try JSONEncoder().encode(PromptRequest(text: "hi", direct: true)), encoding: .utf8)!
        #expect(direct.contains(#""direct":true"#))
    }

    @Test func questPrefixesBecomeLabels() {
        let roles = ["STRATEGIST", "BUILDER"]
        #expect(QuestMessages.label("[STRATEGIST] Build the switch first", roles: roles) == (.role("STRATEGIST"), "Build the switch first"))
        #expect(QuestMessages.label("[strategist] lower case", roles: roles) == (.role("STRATEGIST"), "lower case"))
        #expect(QuestMessages.label("[quest] BUILDER is ready.", roles: roles) == (.note, "BUILDER is ready."))
        // Not a role of this quest, or no prefix: the user's own words, untouched.
        #expect(QuestMessages.label("[WIP] my notes", roles: roles) == (.plain, "[WIP] my notes"))
        #expect(QuestMessages.label("Push it", roles: roles) == (.plain, "Push it"))
        #expect(QuestMessages.label("[unclosed", roles: roles) == (.plain, "[unclosed"))
    }

    @Test func roleStatesShowWhenThereIsNoSession() {
        #expect(Quests.member("BUILDER", leads: false, agent: nil, stage: .underway, pendings: [:], state: .gone).line == "gone")
        #expect(Quests.member("BUILDER", leads: false, agent: nil, stage: .underway, pendings: [:], state: .live).line == "starting…")
        #expect(Quests.member("BUILDER", leads: false, agent: nil, stage: .brief, pendings: [:], state: .notStarted).line == "waits for the brief")
        #expect(Quests.member("BUILDER", leads: false, agent: nil, stage: .underway, pendings: [:], state: .notStarted).line == "not started")
    }

    @Test func theFormChecksTheBackendsLimits() {
        var d = QuestDraft()
        d.project = "p"
        d.goal = String(repeating: "g", count: 201)
        #expect(d.problems == ["The goal is too long: at most 200 characters."])
        d.goal = "Goal"
        d.roles[1].name = "BUILDER AND TESTER"   // 18 characters
        #expect(d.problems == ["Role names are at most 16 characters."])
        d.roles[1].name = "BUILD/TEST"
        #expect(d.problems == ["Role names use letters, digits, spaces, - and _ only."])
        d.roles[1].name = "BUILD-TEST_2"
        d.roles[1].summary = "  "
        #expect(d.problems == ["Every role needs a summary."])
        d.roles[1].summary = String(repeating: "s", count: 301)
        #expect(d.problems == ["Summaries are at most 300 characters."])
        d.roles[1].summary = "Builds."
        #expect(d.canStart)
        // At most five roles: + ROLE stops there.
        d.addRole(); d.addRole(); d.addRole()
        #expect(d.roles.count == 5 && !d.canAddRole)
    }

    @Test func membersComeFromRolesOrFromTheirOwnQuestField() {
        let agents = [agent("lead", .working), agent("build", .idle), agent("loose", .idle),
                      agent("extra", .idle, quest: "q1", role: "TESTER")]
        let ids = Quests.memberIDs([quest(roles: party)], agents: agents)
        #expect(ids == [h("lead"), h("build"), h("extra")])
        // A role without an agent id, found through the session's own quest and role.
        let byField = Quests.memberIDs([quest(roles: [QuestRole(name: "BUILDER")])], agents: [agent("x", .idle, quest: "q1", role: "builder")])
        #expect(byField == [h("x")])
    }

    @Test func boxesPutTheLeaderFirstAndSayWhatEachMemberDoes() {
        let roles = [QuestRole(name: "builder", agent: h("build")), QuestRole(name: "STRATEGIST", leads: true, agent: h("lead")), QuestRole(name: "REVIEWER")]
        let pending = Pending(fingerprint: "f", screen: "", options: [], kind: .permission, tool: "Bash")
        let agents = [agent("lead", .working), agent("build", .blocked), agent("extra", .idle, quest: "q1", role: "TESTER")]
        let box = Quests.boxes([quest(roles: roles)], agents: agents, pendings: [h("build"): pending])[0]
        #expect(box.members.map(\.role) == ["STRATEGIST", "BUILDER", "REVIEWER", "TESTER"])
        #expect(box.members.map(\.line) == ["steering", "wants Bash", "not started", "ready"])
        #expect(box.members[1].kind == .waiting && box.members[2].kind == .notStarted)
        #expect(box.needsYou && box.mark == "!" && box.leader?.agent?.id == h("lead"))
        #expect(box.members[0].letter == "S")
    }

    @Test func membersWaitForTheBriefEarlyOnAndQuestsThatNeedYouComeFirst() {
        let early = Quests.boxes([quest(stage: .brief, roles: party)], agents: [agent("lead", .working)], pendings: [:])[0]
        #expect(early.members.map(\.line) == ["steering", "waits for the brief", "waits for the brief"])
        #expect(early.mark == "…" && !early.needsYou)
        let calm = quest("calm", roles: [QuestRole(name: "A", leads: true, agent: h("c"))])
        let urgent = quest("urgent", roles: [QuestRole(name: "A", leads: true, agent: h("u"))])
        let boxes = Quests.boxes([calm, urgent], agents: [agent("c", .idle), agent("u", .blocked)], pendings: [:])
        #expect(boxes.map(\.id) == [h("urgent"), h("calm")])
        #expect(boxes[1].mark == "z")
    }

    @Test func membershipNamesTheRoleAndTheLeader() {
        let boxes = Quests.boxes([quest(stage: .brief, roles: party)], agents: [agent("lead", .working), agent("build", .idle)], pendings: [:])
        let builder = Quests.membership(h("build"), boxes: boxes)
        #expect(builder?.title == "BUILDER · Party on iPhone")
        #expect(builder?.leads == false && builder?.leaderID == h("lead") && builder?.leaderRole == "STRATEGIST")
        #expect(builder?.running == 2 && builder?.roles == ["STRATEGIST", "BUILDER", "REVIEWER"])
        #expect(Quests.membership(h("nobody"), boxes: boxes) == nil)
        // BRIEF OK: only the leader, only while the brief is worked out and not yet agreed.
        #expect(Quests.showsBriefOK(Quests.membership(h("lead"), boxes: boxes)))
        var agreed = quest(stage: .brief, roles: party)
        agreed.briefAgreedAt = .now
        let after = Quests.boxes([agreed], agents: [agent("lead", .working)], pendings: [:])
        #expect(!Quests.showsBriefOK(Quests.membership(h("lead"), boxes: after)))
        #expect(!Quests.showsBriefOK(builder))
        let underway = Quests.boxes([quest(stage: .underway, roles: party)], agents: [agent("lead", .working)], pendings: [:])
        #expect(!Quests.showsBriefOK(Quests.membership(h("lead"), boxes: underway)))
        #expect(!Quests.showsBriefOK(nil))
    }

    @Test func progressMarksDoneNowAndLater() {
        #expect(Quests.progress(.underway).map(\.state) == [.done, .done, .now, .later, .later])
        #expect(Quests.progress(.party).map(\.state) == [.now, .later, .later, .later, .later])
        #expect(Quests.progress(.unknown).allSatisfy { $0.state == .later })
        #expect(Quests.progress(nil).count == 5)
    }

    @Test func theFormNeedsAProjectAGoalAndOneLeader() {
        var d = QuestDraft()
        #expect(d.roles.map(\.name) == ["STRATEGIST", "BUILDER", "REVIEWER"] && d.roles.filter(\.leads).count == 1)
        #expect(d.problems == ["Pick a project.", "Write the goal."])
        d.project = "pocketfold"
        d.goal = "  Party on iPhone  "
        #expect(d.canStart)
        let r = d.request
        #expect(r?.goal == "Party on iPhone" && r?.roles.map(\.leads) == [true, false, false])

        d.roles[2].name = "builder "
        #expect(d.problems == ["Role names must differ."])
        d.roles[2].name = "  "
        #expect(d.problems == ["Every role needs a name."])
        d.roles[2].name = "reviewer"
        #expect(d.request?.roles[2].name == "REVIEWER")
    }

    @Test func rolesCanBeAddedRemovedAndLeadPassesOn() {
        var d = QuestDraft()
        d.addRole()
        #expect(d.roles.last?.name == "MEMBER 4" && d.roles.last?.leads == false)
        d.addRole()
        #expect(d.roles.last?.name == "MEMBER 5")
        let builder = d.roles[1].id
        d.makeLeader(builder)
        #expect(d.roles.filter(\.leads).map(\.id) == [builder])
        d.removeRole(builder)
        #expect(d.roles[0].name == "STRATEGIST" && d.roles[0].leads && d.roles.filter(\.leads).count == 1)
        while d.roles.count > 1 { d.removeRole(d.roles.last!.id) }
        d.removeRole(d.roles[0].id)
        #expect(d.roles.count == 1 && d.roles[0].leads)
    }
}

struct PairingLinkTests {
    private func parse(_ link: String, loopback: Bool = false) -> Result<ServerConfig, PairingLink.Problem> {
        PairingLink.config(from: URL(string: link)!, allowLoopback: loopback)
    }

    @Test func goodLink() {
        #expect(parse("pocketfold://add?host=mybox.tail1234.ts.net") == .success(ServerConfig(host: "mybox.tail1234.ts.net")!))
        // Case and the other spellings of "add" don't matter.
        #expect(parse("PocketFold://ADD?host=MyBox.tail1234.ts.net") == .success(ServerConfig(host: "mybox.tail1234.ts.net")!))
        #expect(parse("pocketfold:///add?host=mybox.tail1234.ts.net") == .success(ServerConfig(host: "mybox.tail1234.ts.net")!))
        #expect(parse("pocketfold://add/?host=mybox.tail1234.ts.net") == .success(ServerConfig(host: "mybox.tail1234.ts.net")!))
    }

    @Test func missingOrEmptyHost() {
        #expect(parse("pocketfold://add") == .failure(.missingHost))
        #expect(parse("pocketfold://add?name=mybox") == .failure(.missingHost))
        #expect(parse("pocketfold://add?host=") == .failure(.missingHost))
        #expect(parse("pocketfold://add?host=%20%20") == .failure(.missingHost))
    }

    @Test func badHost() {
        #expect(parse("pocketfold://add?host=my%20box") == .failure(.badHost("my box")))
        #expect(parse("pocketfold://add?host=mybox.ts.net/evil") == .failure(.badHost("mybox.ts.net/evil")))
        #expect(parse("pocketfold://add?host=user@mybox.ts.net") == .failure(.badHost("user@mybox.ts.net")))
        #expect(parse("pocketfold://add?host=https://mybox.ts.net") == .failure(.badHost("https://mybox.ts.net")))
    }

    @Test func percentEncodedHost() {
        #expect(parse("pocketfold://add?host=mybox%2Etail1234%2Ets%2Enet") == .success(ServerConfig(host: "mybox.tail1234.ts.net")!))
    }

    @Test func extraQueryItemsAreIgnored() {
        #expect(parse("pocketfold://add?name=Mac%20mini&host=mybox.tail1234.ts.net&v=2") == .success(ServerConfig(host: "mybox.tail1234.ts.net")!))
        // The first host counts.
        #expect(parse("pocketfold://add?host=mybox.tail1234.ts.net&host=other.ts.net") == .success(ServerConfig(host: "mybox.tail1234.ts.net")!))
    }

    @Test func otherSchemeOrAction() {
        #expect(parse("https://add?host=mybox.tail1234.ts.net") == .failure(.notPairingLink))
        #expect(parse("pocket://add?host=mybox.tail1234.ts.net") == .failure(.notPairingLink))
        // The name before Pocket Fold: no longer taken, on purpose (nobody else used it).
        #expect(parse("herdrpocket://add?host=mybox.tail1234.ts.net") == .failure(.notPairingLink))
        #expect(parse("pocketfold://remove?host=mybox.tail1234.ts.net") == .failure(.notPairingLink))
        #expect(parse("pocketfold://add/more?host=mybox.tail1234.ts.net") == .failure(.notPairingLink))
        #expect(parse("pocketfold://?host=mybox.tail1234.ts.net") == .failure(.notPairingLink))
    }

    @Test func loopbackOnlyWhenAllowed() {
        #expect(parse("pocketfold://add?host=127.0.0.1:8743") == .failure(.loopback("127.0.0.1:8743")))
        #expect(parse("pocketfold://add?host=localhost") == .failure(.loopback("localhost")))
        #expect(parse("pocketfold://add?host=127.0.0.1:8743", loopback: true) == .success(ServerConfig(host: "127.0.0.1:8743")!))
    }
}
