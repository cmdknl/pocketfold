import SwiftUI

struct SessionView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p
    @Environment(\.scenePhase) private var phase
    @State private var model: SessionModel
    @State private var expanded: Set<String> = []
    @State private var output: ToolRow?
    @State private var draft = ""
    @State private var sending = false
    @State private var sendError: String?
    @State private var sentCount = 0
    @State private var attachments = Attachments()
    @State private var confirmClose = false
    @State private var closing = false
    /// A quest member opened read-only; "Talk to X directly…" turns the composer on for this visit.
    @State private var talkDirectly = false
    @State private var confirmTalk = false
    @State private var sendingBrief = false
    /// The chat follows its newest message while the reader is at the bottom.
    @State private var follow = ChatFollow()
    @State private var position = ScrollPosition(edge: .bottom)

    init(agentID: String) {
        _model = State(initialValue: SessionModel(agentID: agentID))
    }

    private var agent: Agent? { app.agent(model.agentID) }
    /// Every call about this session goes to its own computer.
    private var client: APIClient? { app.client(for: model.agentID) }
    private var membership: QuestMembership? { app.membership(model.agentID) }
    /// Its computer, while that can't be reached: the bar shows and send is off. The draft and
    /// the picked images stay for when it's back.
    private var down: HostModel? { app.unreachableHost(for: model.agentID) }

    private var title: String { membership?.title ?? agent?.title ?? "Session" }

    private var subtitle: String {
        let base = agent?.headerSubtitle(computer: app.computerLabel(model.agentID)) ?? ""
        guard let membership else { return base }
        if membership.leads { return "quest leader · \(base)" }
        return talkDirectly ? "member · talking directly · \(base)" : "member · read-only · \([agent?.place, app.computerLabel(model.agentID)].compactMap { $0 }.joined(separator: " · "))"
    }

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: title, project: subtitle, onBack: { app.back() },
                         badge: agent?.project, badgeMark: agent?.statusMark) {
                if let membership, membership.leads {
                    closeQuestButton(membership)
                } else if membership == nil {
                    closeButton
                }
            }
            transcript
            bottomBar
        }
        .foregroundStyle(p.fg)
        .task(id: app.messageRevision(model.agentID)) {
            if let client { await model.loadLatest(client) }
        }
        .onChange(of: app.contentEpoch) {
            model.clear()
            follow = ChatFollow()
            Task { if let client { await model.loadLatest(client) } }
        }
        .onChange(of: phase) { _, phase in
            if phase == .background { output = nil }
        }
        .onChange(of: down == nil) { _, back in
            // Back: catch up on what was said meanwhile, and drop the error from a failed send.
            guard back else { return }
            sendError = nil
            Task { if let client { await model.loadLatest(client) } }
        }
        .sheet(item: $output) { row in
            OutputSheet(agentID: model.agentID, row: row)
                // Wide tool output gets room on an iPad; no effect on a phone.
                .presentationSizing(.page)
        }
    }

    private var closeButton: some View {
        Button(closing ? "…" : "CLOSE") { confirmClose = true }
            .font(.dot(13))
            .foregroundStyle(p.muted)
            .frame(minWidth: 52, minHeight: 44)
            .buttonStyle(PressStyle())
            .disabled(closing || agent == nil)
            .accessibilityLabel("Close session")
            // On the button, so the iPad's popover points at CLOSE.
            .confirmationDialog("Close \(agent?.title ?? "this session")?", isPresented: $confirmClose, titleVisibility: .visible) {
                Button("Close session", role: .destructive, action: close)
                Button("Keep it running", role: .cancel) {}
            } message: {
                Text("This ends Claude in its terminal on \(client.map { app.name(ofHost: $0.config.host) } ?? "the PC"), even in the middle of a turn. The conversation stays on the PC and can be resumed there.")
            }
    }

    @ViewBuilder
    private var transcript: some View {
        if model.noHistory {
            StateMessage(title: "No history for this session.", detail: "Pocket couldn't find its Claude transcript. You can still send prompts and answer.")
            Spacer()
        } else if !model.hasLoaded {
            Spacer()
            Text("Loading…").font(.dot(15)).foregroundStyle(p.muted)
            Spacer()
        } else if model.items.isEmpty, model.error == nil {
            // A session started from the phone has no transcript until Claude writes one; the
            // backend then sends messages_appended and this reloads.
            if agent?.hasTranscript == false {
                StateMessage(title: "Claude is starting…", detail: "Messages show up here once it has written its first one.")
            } else {
                StateMessage(title: "No messages yet.", detail: "Send a prompt to get going.")
            }
            Spacer()
        } else if let error = model.error, model.items.isEmpty, let host = client?.config.host {
            let e = error.explanation(host: host, name: app.name(ofHost: host))
            StateMessage(title: e.title, detail: e.detail, action: ("RETRY", {
                Task { if let client { await model.loadLatest(client) } }
            }))
            Spacer()
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if model.nextBefore != nil {
                        Button(model.loadingOlder ? "Loading…" : "▲ Older messages") {
                            Task { if let client { await model.loadOlder(client) } }
                        }
                        .font(.dot(14))
                        .foregroundStyle(p.muted)
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    ForEach(model.items) { item in
                        ChatItemView(
                            speaker: membership?.role ?? "CLAUDE",
                            questRoles: membership?.roles,
                            item: item,
                            isLast: item.id == model.items.last?.id,
                            expanded: expanded.contains(item.id),
                            onExpand: { expanded.insert(item.id) },
                            onOpen: { output = $0 })
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 18)
                .readableColumn()
            }
            .defaultScrollAnchor(.bottom)
            .scrollPosition($position)
            // A new message, yours or a reply, or the keyboard coming up: a reader at the bottom
            // stays at the newest message; one who scrolled up to read is left where they are.
            .onScrollGeometryChange(for: ChatFollow.Geometry.self) { g in
                ChatFollow.Geometry(contentHeight: g.contentSize.height,
                                    containerHeight: g.containerSize.height,
                                    offset: g.contentOffset.y,
                                    insetTop: g.contentInsets.top,
                                    insetBottom: g.contentInsets.bottom)
            } action: { old, new in
                if follow.update(from: old, to: new) { position.scrollTo(edge: .bottom) }
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    /// A quest member reads only, unless you chose to talk to it directly. Its prompts still come
    /// to you. The leader gets BRIEF OK while the brief is worked out.
    @ViewBuilder
    private var bottomBar: some View {
        if agent?.status != .blocked, let membership, !membership.leads, !talkDirectly {
            readOnlyBar(membership)
        } else {
            VStack(spacing: 0) {
                if agent?.status != .blocked, Quests.showsBriefOK(membership) { briefOKBar }
                composerBar
            }
        }
    }

    private func readOnlyBar(_ membership: QuestMembership) -> some View {
        let leader = membership.leaderRole ?? "LEADER"
        return VStack(alignment: .leading, spacing: 10) {
            if let down { UnreachableBar(host: down) }
            Text("Members are read-only. You steer the quest through the leader.")
                .font(.dot(13))
                .foregroundStyle(p.muted)
            HStack(spacing: 10) {
                Button("Talk to \(membership.role) directly…") { confirmTalk = true }
                    .font(.dot(13))
                    .foregroundStyle(p.muted)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 48)
                    .overlay {
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(p.border, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                    }
                    .buttonStyle(PressStyle())
                    .confirmationDialog("Talk to \(membership.role) directly?", isPresented: $confirmTalk, titleVisibility: .visible) {
                        Button("Talk directly") { talkDirectly = true }
                        Button("Message \(leader.capitalized) instead", role: .cancel) {}
                    } message: {
                        Text("The leader steers this quest. A message straight to \(membership.role) can cross its instructions. The composer stays on until you leave this chat.")
                    }
                Spacer(minLength: 0)
                Button {
                    if let id = membership.leaderID { app.path.append(.session(id)) }
                } label: {
                    Text("MESSAGE \(leader) ▶\u{FE0E}")
                        .font(.dot(14))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(p.bg)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 48)
                        .background(p.fg, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(PressStyle())
                .disabled(membership.leaderID == nil)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .readableColumn()
        .overlay(alignment: .top) { Rectangle().fill(p.rule).frame(height: 2) }
    }

    private var briefOKBar: some View {
        HStack(spacing: 12) {
            Text("Happy with the brief?").font(.dot(13)).foregroundStyle(p.muted)
            Spacer(minLength: 0)
            Button(action: sendBriefOK) {
                Text(sendingBrief ? "…" : "BRIEF OK ▶\u{FE0E} start the party")
                    .font(.dot(14))
                    .foregroundStyle(p.bg)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(p.fg, in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(PressStyle())
            .disabled(sendingBrief || down != nil)
            .opacity(down == nil ? 1 : 0.5)
            .accessibilityHint("Tells the leader the brief is agreed, so it starts the other members")
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .readableColumn()
        .overlay(alignment: .top) { Rectangle().fill(p.rule).frame(height: 2) }
    }

    private func closeQuestButton(_ membership: QuestMembership) -> some View {
        Button(closing ? "…" : "CLOSE QUEST") { confirmClose = true }
            .font(.dot(13))
            .foregroundStyle(p.muted)
            .frame(minWidth: 52, minHeight: 44)
            .buttonStyle(PressStyle())
            .disabled(closing)
            .confirmationDialog("Close the quest \u{201C}\(membership.quest.goal)\u{201D}?", isPresented: $confirmClose, titleVisibility: .visible) {
                Button(membership.running == 1 ? "Close 1 session" : "Close all \(membership.running) sessions", role: .destructive) {
                    closeQuest(membership)
                }
                Button("Keep it running", role: .cancel) {}
            } message: {
                Text("This ends every member of the quest in its terminal on \(client.map { app.name(ofHost: $0.config.host) } ?? "the PC"), even mid-turn. The conversations stay on the PC.")
            }
    }

    private func closeQuest(_ membership: QuestMembership) {
        guard let client = app.client(for: membership.quest.id) else { return }
        closing = true
        sendError = nil
        Task {
            defer { closing = false }
            do {
                try await client.closeQuest(membership.quest.id)
                app.didCloseQuest(membership.quest.id)
            } catch {
                sendError = "Couldn't close the quest: " + PocketError.from(error).explanation(host: client.config.host, name: app.name(ofHost: client.config.host)).title
            }
        }
    }

    private func sendBriefOK() {
        guard let quest = membership?.quest, let client = app.client(for: quest.id) else { return }
        sendingBrief = true
        sendError = nil
        Task {
            defer { sendingBrief = false }
            do {
                try await client.briefOK(quest.id)
                sentCount += 1
            } catch PocketError.server(409, "wrong_stage") {
                // Already agreed (from another device, or a double tap): the refresh shows it.
            } catch {
                sendError = PocketError.from(error).explanation(host: client.config.host, name: app.name(ofHost: client.config.host)).title
            }
            await model.loadLatest(client)
            await app.refresh()
        }
    }

    @ViewBuilder
    private var composerBar: some View {
        VStack(spacing: 6) {
            if let down { UnreachableBar(host: down).padding(.bottom, 4) }
            if agent?.status == .blocked {
                HStack(spacing: 12) {
                    Text("Answer the prompt first.").font(.dot(15))
                    Spacer()
                    Button { app.path.append(.answer(model.agentID)) } label: {
                        Text("▶\u{FE0E} ANSWER")
                            .font(.dot(16))
                            .padding(.horizontal, 16)
                            .frame(minHeight: 52)
                            .foregroundStyle(p.onAcc)
                            .background(p.acc, in: RoundedRectangle(cornerRadius: 26))
                    }
                    .buttonStyle(PressStyle())
                }
            } else {
                if let sendError {
                    Text(sendError).font(.dot(13)).foregroundStyle(p.muted).frame(maxWidth: .infinity, alignment: .leading)
                }
                AttachmentStrip(attachments: attachments)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(alignment: .bottom, spacing: 8) {
                    PhotoButton(attachments: attachments, client: down == nil ? client : nil)
                    MessageField(placeholder: "Say something…", text: $draft, lines: 1...5,
                                 attachments: attachments, client: down == nil ? client : nil, accessibilityLabel: "Message")
                        .padding(.horizontal, 14)
                        .padding(.vertical, 14)
                        .doubleBorder()
                    Button(action: send) {
                        Text(sending ? "…" : "A")
                            .font(.dot(26))
                            .foregroundStyle(p.bg)
                            .frame(width: 58, height: 58)
                            .background(p.fg, in: Circle())
                            .overlay { Circle().strokeBorder(p.bg, lineWidth: 2).padding(4) }
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel("Send")
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSend)
                    .opacity(canSend ? 1 : 0.5)
                    .sensoryFeedback(.impact(weight: .medium), trigger: sentCount)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .readableColumn()
        .overlay(alignment: .top) { Rectangle().fill(p.rule).frame(height: 2) }
    }

    private func close() {
        guard let client else { return }
        closing = true
        sendError = nil
        Task {
            defer { closing = false }
            do {
                try await client.close(model.agentID)
                app.didClose(model.agentID)
            } catch {
                sendError = "Couldn't close: " + PocketError.from(error).explanation(host: client.config.host, name: app.name(ofHost: client.config.host)).title
            }
        }
    }

    /// Text or at least one uploaded image, and no upload still running.
    private var canSend: Bool {
        let hasText = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return down == nil && !sending && !attachments.isBusy && (hasText || !attachments.readyIDs.isEmpty)
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let images = attachments.readyIDs
        guard canSend, let client else { return }
        sending = true
        sendError = nil
        Task {
            defer { sending = false }
            do {
                // A member only has a composer after the confirmed "Talk to … directly".
                let direct = membership.map { !$0.leads } ?? false
                try await client.prompt(model.agentID, text: text, images: images, direct: direct)
                draft = ""
                attachments.clear()
                sentCount += 1
                await model.loadLatest(client)
            } catch {
                let e = PocketError.from(error)
                sendError = switch e.code {
                case "agent_blocked": "Claude is waiting on a prompt. Answer it first."
                case "member_needs_direct": "Members take prompts from their leader. Use Talk directly first."
                case "payload_too_large": "That message is too long."
                case "bad_request" where !images.isEmpty: "The PC refused an image. Remove it and add it again."
                case "bad_request": "That message is too long."
                default: e.explanation(host: client.config.host, name: app.name(ofHost: client.config.host)).title
                }
            }
        }
    }
}

private struct ChatItemView: View {
    @Environment(\.palette) private var p
    /// Name plates: CLAUDE and YOU, or in a quest the member's role and, for a member, the
    /// leader's role (the leader is who prompts it).
    var speaker = "CLAUDE"
    /// In a quest chat: its role names, so `[STRATEGIST] …` and `[quest] …` get their own labels.
    var questRoles: [String]? = nil
    @Environment(\.horizontalSizeClass) private var sizeClass
    let item: ChatItem
    let isLast: Bool
    let expanded: Bool
    let onExpand: () -> Void
    let onOpen: (ToolRow) -> Void

    var body: some View {
        switch item {
        case .user(_, let raw):
            let (full, images) = ImageRefs.split(raw)
            let (label, text) = questRoles.map { QuestMessages.label(full, roles: $0) } ?? (.plain, full)
            if label == .note {
                // The backend's note to the leader: a small system line, not a bubble.
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("QUEST").font(.dot(10)).tracking(0.8)
                        .padding(.horizontal, 4)
                        .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(p.border, lineWidth: 1) }
                    Text(text).font(.mono(12)).textSelection(.enabled)
                }
                .foregroundStyle(p.muted)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 2)
            } else {
                // The user's own prompts are inverted; the leader's prompts to a member are a box
                // with the leader's role on it.
                let fromRole: String? = if case .role(let name) = label { name } else { nil }
                VStack(alignment: .trailing, spacing: 8) {
                    if !text.isEmpty {
                        Text(text).font(.dot(15)).textSelection(.enabled)
                    }
                    if images > 0 {
                        HStack(spacing: 6) { ForEach(0..<images, id: \.self) { _ in ImageChip() } }
                    }
                }
                    .foregroundStyle(fromRole == nil ? p.bg : p.fg)
                    .padding(.horizontal, 12)
                    .padding(.top, 14)
                    .padding(.bottom, 10)
                    .background(fromRole == nil ? p.fg : p.sel, in: RoundedRectangle(cornerRadius: 4))
                    .overlay {
                        if fromRole != nil { RoundedRectangle(cornerRadius: 4).strokeBorder(p.border, lineWidth: 2) }
                    }
                    .namePlate(fromRole ?? "YOU", trailing: true)
                    .frame(maxWidth: sizeClass == .regular ? 480 : 320, alignment: .trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.top, 6)
            }
        case .assistant(_, let text):
            Text(markdown(text))
                .font(.dot(15))
                .lineSpacing(4)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.top, 18)
                .padding(.bottom, isLast ? 20 : 12)
                .doubleBorder()
                .namePlate(speaker)
                .overlay(alignment: .bottomTrailing) {
                    if isLast { MoreArrow().padding(.trailing, 12).padding(.bottom, 6) }
                }
                .padding(.top, 6)
        case .tools(_, let rows):
            let visible = ChatItems.visibleRows(rows, expanded: expanded)
            VStack(spacing: 0) {
                ForEach(visible.head) { row in toolRow(row) }
                if visible.hidden > 0 {
                    Button(action: onExpand) {
                        Text("▸ \(visible.hidden) more steps")
                            .font(.dot(13))
                            .foregroundStyle(p.muted)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(.leading, 4)
                    }
                    .buttonStyle(PressStyle())
                    divider
                }
                ForEach(visible.tail) { row in toolRow(row) }
            }
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 2)
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(p.rule, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topLeading) {
                Text("LOG")
                    .font(.dot(11, relativeTo: .caption2))
                    .foregroundStyle(p.muted)
                    .padding(.horizontal, 5)
                    .background(p.bg)
                    .offset(x: 10, y: -8)
                    .accessibilityHidden(true)
            }
            .padding(.top, 4)
        case .divider:
            HStack(spacing: 8) {
                dashes
                Text("earlier history summarized").font(.dot(12)).foregroundStyle(p.muted).fixedSize()
                dashes
            }
            .padding(.vertical, 6)
        }
    }

    private func toolRow(_ row: ToolRow) -> some View {
        Button { onOpen(row) } label: {
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 6) {
                    ToolIcon(label: row.label)
                    Text(row.label)
                        .font(.dot(12))
                        .foregroundStyle(p.muted)
                        .lineLimit(1)
                }
                .frame(width: 66, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.summary.isEmpty ? "(earlier call)" : row.summary)
                        .font(.mono(12.5))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let line = row.previewLine {
                        Text(line).font(.mono(11.5)).foregroundStyle(p.muted).lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                outcome(row)
            }
            .padding(.horizontal, 4)
            .frame(minHeight: 48)
        }
        .buttonStyle(PressStyle())
        .disabled(!row.hasResult)
        .overlay(alignment: .bottom) { if row.id != lastRowID { divider } }
        .accessibilityHint(row.hasResult ? "Shows the full output" : "")
    }

    @ViewBuilder
    private func outcome(_ row: ToolRow) -> some View {
        if row.isError {
            Text("ERR")
                .font(.dot(13))
                .padding(.horizontal, 5)
                .foregroundStyle(p.bg)
                .background(p.fg)
        } else if row.hasResult {
            Text("ok").font(.dot(13)).foregroundStyle(p.muted)
        } else if isLast {
            BlinkingCursor()
        } else {
            Text("—").font(.dot(13)).foregroundStyle(p.muted)
        }
    }

    private var divider: some View {
        Rectangle().fill(p.rule).frame(height: 1)
    }

    private var dashes: some View {
        Rectangle()
            .stroke(p.muted, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            .frame(height: 1)
    }

    private var lastRowID: String? {
        if case .tools(_, let rows) = item { return rows.last?.id }
        return nil
    }

    /// Inline markdown, with `code` (paths, hashes, branches) as chips.
    private func markdown(_ text: String) -> AttributedString {
        var s = (try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        for run in s.runs where run.inlinePresentationIntent?.contains(.code) == true {
            s[run.range].font = .mono(13.5)
            s[run.range].backgroundColor = p.sel
            s[run.range].foregroundColor = p.hi
        }
        return s
    }
}

/// The dialog box's "more" arrow, blinking on Claude's latest message.
private struct MoreArrow: View {
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.6)) { context in
            let on = reduceMotion || Int(context.date.timeIntervalSinceReferenceDate / 0.6) % 2 == 0
            Text("▼\u{FE0E}").font(.dot(11)).foregroundStyle(on ? p.fg : .clear)
        }
        .accessibilityHidden(true)
    }
}

private struct BlinkingCursor: View {
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.6)) { context in
            let on = reduceMotion || Int(context.date.timeIntervalSinceReferenceDate / 0.6) % 2 == 0
            Text("▮").font(.dot(14)).foregroundStyle(on ? p.fg : .clear)
        }
        .accessibilityLabel("Running")
    }
}
