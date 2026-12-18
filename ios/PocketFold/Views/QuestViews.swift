import SwiftUI

/// A member's portrait: its role letter in a square. The leader is drawn inverted; a member
/// waiting on you has a red mark; one that hasn't started is dimmed.
struct RoleMark: View {
    @Environment(\.palette) private var p
    let letter: String
    var leads = false
    var mark: String? = nil
    var waiting = false
    /// On a red row: drawn in the row's ink.
    var onAccent = false
    var size: CGFloat = 30

    var body: some View {
        let ink = onAccent ? p.onAcc : p.fg
        Text(letter)
            .font(.dot(size * 0.5))
            .foregroundStyle(leads ? (onAccent ? p.acc : p.bg) : (waiting && !onAccent ? p.acc : ink))
            .frame(width: size, height: size)
            .background(leads ? ink : .clear, in: RoundedRectangle(cornerRadius: 4))
            .overlay {
                RoundedRectangle(cornerRadius: 4).strokeBorder(waiting && !onAccent ? p.acc : ink, lineWidth: 2)
            }
            .overlay(alignment: .bottomTrailing) {
                if let mark {
                    Text(mark)
                        .font(.dot(10))
                        .foregroundStyle(waiting ? p.onAcc : p.fg)
                        .frame(width: 14, height: 14)
                        .background(waiting ? p.acc : p.bg, in: RoundedRectangle(cornerRadius: 3))
                        .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(waiting ? (onAccent ? p.onAcc : p.acc) : p.border, lineWidth: 1) }
                        .offset(x: 5, y: 5)
                }
            }
            .accessibilityHidden(true)
    }
}

/// PARTY · BRIEF · UNDERWAY · REVIEW · DONE, with the current step inverted.
struct ProgressLine: View {
    @Environment(\.palette) private var p
    let stage: QuestStage?
    var size: CGFloat = 11

    var body: some View {
        let steps = Quests.progress(stage)
        HStack(spacing: 4) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, item in
                if i > 0 { Text("·").foregroundStyle(p.muted) }
                Text(item.step.rawValue.uppercased())
                    .foregroundStyle(item.state == .now ? p.bg : item.state == .done ? p.fg : p.muted)
                    .padding(.horizontal, item.state == .now ? 4 : 0)
                    .background(item.state == .now ? p.fg : .clear, in: RoundedRectangle(cornerRadius: 2))
            }
        }
        .font(.dot(size))
        .tracking(0.6)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Stage: \(stage.map { $0.rawValue } ?? "unknown")")
    }
}

/// A quest on home: one box with the goal, the progress line and a row per member, by role.
/// Tapping the header opens the leader; a member row opens that member.
struct QuestBoxView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p
    let box: QuestBox

    var body: some View {
        let waiting = box.needsYou
        VStack(alignment: .leading, spacing: 8) {
            Button { open(box.leader) } label: {
                HStack(spacing: 12) {
                    ProjectBadge(project: box.quest.project, mark: box.mark, size: 34, urgentMark: waiting)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(box.quest.goal).font(.dot(16)).lineLimit(2).multilineTextAlignment(.leading)
                        Text([box.quest.project, app.computerLabel(box.quest.id), "\(box.members.count) members"]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.mono(12, relativeTo: .caption)).foregroundStyle(p.muted).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityHint("Opens the leader's chat")
            ProgressLine(stage: box.quest.stage)
            if let line = box.quest.line, !line.isEmpty {
                Text("\u{201C}\(line)\u{201D}").font(.mono(11)).foregroundStyle(p.muted).lineLimit(2)
            }
            VStack(spacing: 4) {
                ForEach(box.members) { member in
                    MemberRow(member: member, selected: member.agent.map { app.openAgentID == $0.id } ?? false) {
                        open(member)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .doubleBorder(color: waiting ? p.acc : nil)
        .modifier(QuestTag(waiting: waiting))
    }

    private func open(_ member: QuestMember?) {
        if let agent = member?.agent { app.open(agent) }
    }
}

private struct MemberRow: View {
    @Environment(\.palette) private var p
    let member: QuestMember
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let waiting = member.kind == .waiting
        Button(action: action) {
            HStack(spacing: 12) {
                RoleMark(letter: member.letter, leads: member.leads, mark: member.agent?.statusMark,
                         waiting: waiting, onAccent: waiting)
                VStack(alignment: .leading, spacing: 2) {
                    Text(member.role + (member.leads ? " ★" : "")).font(.dot(14)).lineLimit(1)
                    Text(member.line)
                        .font(.mono(12, relativeTo: .caption))
                        .foregroundStyle(waiting ? p.accMuted : p.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
            }
            .foregroundStyle(waiting ? p.onAcc : p.fg)
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(minHeight: 52)
            .background(waiting ? p.acc : selected ? p.sel : .clear, in: RoundedRectangle(cornerRadius: 4))
            .overlay { if selected { RoundedRectangle(cornerRadius: 4).strokeBorder(waiting ? p.onAcc : p.fg, lineWidth: 2) } }
            .opacity(member.kind == .notStarted || member.kind == .gone ? 0.5 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .disabled(member.agent == nil)
        .accessibilityElement(children: .combine)
        .accessibilityHint(waiting ? "Opens the prompt" : member.agent == nil ? "" : "Opens the member's chat, read-only")
    }
}

/// Quiet and dashed, like + New session.
struct NewQuestRow: View {
    @Environment(\.palette) private var p
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                QuestBubble()
                Text("New quest").font(.dot(16))
            }
            .foregroundStyle(p.muted)
            .frame(maxWidth: .infinity, minHeight: 56)
            .contentShape(Rectangle())
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(p.border, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
            }
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(PressStyle())
    }
}

/// A quest in Party: one card with the goal, the progress line and the members as portraits.
/// The card opens the leader; a portrait opens that member. Wide on iPad, stacked on the phone.
struct QuestCard: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p
    let box: QuestBox
    var wide = true

    var body: some View {
        let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 24)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    ProjectBadge(project: box.quest.project, mark: box.mark, size: 30, urgentMark: box.needsYou)
                    Text(box.quest.goal).font(.dot(wide ? 18 : 15)).lineLimit(2)
                }
                Text(subtitle).font(.mono(11)).foregroundStyle(p.muted).lineLimit(1)
                ProgressLine(stage: box.quest.stage).padding(.top, 4)
                if let line = box.quest.line, !line.isEmpty {
                    Text("leader: \u{201C}\(line)\u{201D}").font(.mono(11)).foregroundStyle(p.muted).lineLimit(2)
                }
            }
            .frame(maxWidth: wide ? 320 : .infinity, alignment: .leading)
            HStack(alignment: .top, spacing: wide ? 18 : 10) {
                ForEach(box.members) { member in
                    Button { if let id = member.agent?.id { app.openFromOverview(id) } } label: {
                        VStack(spacing: 4) {
                            RoleMark(letter: member.letter, leads: member.leads,
                                     mark: member.kind == .waiting ? "!" : nil, waiting: member.kind == .waiting, size: wide ? 44 : 34)
                            Text(member.role).font(.dot(10)).lineLimit(1).minimumScaleFactor(0.7)
                            Text(member.line).font(.dot(10)).foregroundStyle(member.kind == .waiting ? p.acc : p.muted)
                                .lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .frame(width: wide ? 86 : 72)
                        .opacity(member.kind == .notStarted || member.kind == .gone ? 0.5 : 1)
                    }
                    .buttonStyle(PressStyle())
                    .disabled(member.agent == nil)
                }
            }
            if wide {
                Spacer(minLength: 0)
                // Since the quest started, over all members.
                VStack(spacing: 0) {
                    StatRow(label: "tool calls", value: StatFormat.count(box.quest.stats?.toolCalls))
                    StatRow(label: "worked", value: StatFormat.minutes(box.quest.stats?.workedMinutes))
                    StatRow(label: "waited on you", value: StatFormat.minutes(box.quest.stats?.waitedMinutes))
                }
                .frame(width: 200)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doubleBorder(color: box.needsYou ? p.acc : nil)
        .modifier(QuestTag(waiting: box.needsYou))
        .contentShape(Rectangle())
        .onTapGesture { if let id = box.leader?.agent?.id { app.openFromOverview(id) } }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { if let id = box.leader?.agent?.id { app.openFromOverview(id) } }
    }

    private var subtitle: String {
        var parts = [box.quest.project]
        if let computer = app.computerLabel(box.quest.id) { parts.append(computer) }
        parts.append("\(box.members.count) members")
        if let started = box.quest.createdAt {
            parts.append("started \(started.formatted(date: .omitted, time: .shortened))")
        }
        return parts.joined(separator: " · ")
    }
}

/// Party's quests, above the project cards, with NEW QUEST under them. Nothing when the backend
/// has no quests.
struct QuestCards: View {
    @Environment(AppModel.self) private var app
    let wide: Bool

    var body: some View {
        if app.questsSupported {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(app.questBoxes) { QuestCard(box: $0, wide: wide) }
                if app.canStartSessions {
                    NewQuestRow { app.newQuest() }
                        .frame(maxWidth: wide ? 260 : .infinity)
                }
            }
        }
    }
}

/// NEW QUEST: pick a project, write the goal, form the party. Starts the leader only.
struct NewQuestView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p
    @State private var draft = QuestDraft()
    /// The computer it starts on; picked when there are two or more.
    @State private var hostID: String?
    @State private var editing: UUID?
    @State private var starting = false
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    QuestBubble()
                    Text("NEW QUEST").font(.dot(18))
                }
                .accessibilityElement(children: .combine)
                Spacer()
                Button("CANCEL") { cancel() }
                    .font(.dot(14))
                    .foregroundStyle(p.muted)
                    .frame(minWidth: 64, minHeight: 44)
                    .buttonStyle(PressStyle())
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .overlay(alignment: .bottom) { Rectangle().fill(p.rule).frame(height: 2) }
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if app.hosts.count >= 2 {
                        ComputerBox(selection: $hostID, disabled: starting, unavailable: Self.noQuests)
                    }
                    projectBox
                    goalBox
                    partyBox
                    if let problem {
                        Text(problem).font(.dot(14)).padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading).doubleBorder()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 22)
                .padding(.bottom, 12)
                .readableColumn()
            }
            .scrollDismissesKeyboard(.interactively)
            footer
        }
        .foregroundStyle(p.fg)
        .background(p.bg)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: hostID) {
            if hostID == nil { hostID = ComputerBox.preselect(app, unavailable: Self.noQuests) }
            guard let host else { return }
            await host.loadProjects()
            if draft.project == nil, let only = host.projects, only.count == 1 { draft.project = only[0].key }
        }
        .onChange(of: hostID) { draft.project = nil }
        .sensoryFeedback(.selection, trigger: draft.project)
    }

    private var host: HostModel? { app.hosts.first { $0.config.host == hostID } }
    /// The picked computer, while it can't be reached: the bar shows and START QUEST is off.
    private var down: HostModel? { host.flatMap { $0.unreachable ? $0 : nil } }
    private var projects: [Project]? { host?.projects }

    private static func noQuests(_ host: HostModel) -> String? { host.quests == nil ? "no quests" : nil }

    private var projectBox: some View {
        VStack(spacing: 0) {
            if host == nil {
                Text("Pick a computer first.").font(.dot(15)).foregroundStyle(p.muted).padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let projects {
                if projects.isEmpty {
                    Text("No project folders are set up. Add a [projects] table to the backend config on your computer.")
                        .font(.dot(14)).foregroundStyle(p.muted).padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(projects) { item in
                    let selected = draft.project == item.key
                    Button { draft.project = item.key } label: {
                        HStack(spacing: 10) {
                            Text("▶\u{FE0E}").font(.dot(16)).foregroundStyle(selected ? p.fg : .clear).frame(width: 16)
                            ProjectBadge(project: item.key, size: 26)
                            Text(item.key).font(.mono(15, semibold: selected))
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 52)
                        .background(selected ? p.sel : .clear)
                    }
                    .buttonStyle(PressStyle())
                    .disabled(starting)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            } else {
                Text("Loading…").font(.dot(15)).foregroundStyle(p.muted).padding(14)
            }
        }
        .padding(.top, 8)
        .doubleBorder()
        .boxTag("PROJECT")
    }

    private var goalBox: some View {
        TextField("What should the party achieve?", text: $draft.goal, axis: .vertical)
            .font(.dot(16))
            .textInputAutocapitalization(.sentences)
            .lineLimit(2...6)
            .disabled(starting)
            .padding(.horizontal, 14)
            .padding(.top, 18)
            .padding(.bottom, 14)
            .doubleBorder()
            .boxTag("GOAL")
            .accessibilityLabel("Goal")
    }

    private var partyBox: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 0) {
                ForEach($draft.roles) { $role in
                    roleRow($role, isLast: role.id == draft.roles.last?.id)
                }
            }
            .padding(.top, 8)
            .doubleBorder()
            .boxTag("PARTY · \(draft.roles.count) ROLES")
            HStack(alignment: .center, spacing: 12) {
                Button("+ ROLE") { draft.addRole(); editing = draft.roles.last?.id }
                    .font(.dot(14))
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(p.border, style: StrokeStyle(lineWidth: 2, dash: [5, 4])) }
                    .buttonStyle(PressStyle())
                    .disabled(starting || !draft.canAddRole)
                    .opacity(draft.canAddRole ? 1 : 0.4)
                    .accessibilityHint(draft.canAddRole ? "" : "A quest has at most \(QuestLimits.roles.upperBound) roles")
                Text("Starts the leader only, in manual mode. It starts the others once you agree the brief.")
                    .font(.mono(11)).foregroundStyle(p.muted)
            }
        }
    }

    private func roleRow(_ role: Binding<RoleDraft>, isLast: Bool) -> some View {
        let r = role.wrappedValue
        let isEditing = editing == r.id
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Button { draft.makeLeader(r.id) } label: {
                    RoleMark(letter: String(r.name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased(), leads: r.leads, size: 32)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(r.leads ? "\(r.name) leads" : "Make \(r.name) the leader")
                VStack(alignment: .leading, spacing: 3) {
                    if isEditing {
                        TextField("ROLE NAME", text: role.name)
                            .font(.dot(15))
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                        TextField("What this role does", text: role.summary, axis: .vertical)
                            .font(.mono(12))
                            .lineLimit(1...4)
                    } else {
                        HStack(spacing: 6) {
                            Text(r.name.isEmpty ? "(no name)" : r.name.uppercased()).font(.dot(15))
                            if r.leads {
                                Text("★ LEADS").font(.dot(10)).padding(.horizontal, 4)
                                    .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(p.border, lineWidth: 1) }
                            }
                        }
                        Text(r.summary.isEmpty ? "No summary yet." : r.summary)
                            .font(.mono(12)).foregroundStyle(p.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 0) {
                    Button(isEditing ? "DONE" : "EDIT") { editing = isEditing ? nil : r.id }
                        .frame(minWidth: 52, minHeight: 36)
                    if draft.roles.count > 1 {
                        Button("REMOVE") {
                            if editing == r.id { editing = nil }
                            draft.removeRole(r.id)
                        }
                        .frame(minWidth: 52, minHeight: 36)
                    }
                }
                .font(.dot(12))
                .foregroundStyle(p.muted)
                .buttonStyle(PressStyle())
            }
            if !r.leads {
                Button("☆ Make leader") { draft.makeLeader(r.id) }
                    .font(.dot(11)).foregroundStyle(p.muted).buttonStyle(PressStyle())
                    .padding(.leading, 42)
            }
        }
        .disabled(starting)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) {
            if !isLast { Rectangle().fill(p.rule).frame(height: 1).padding(.horizontal, 8) }
        }
    }

    private var footer: some View {
        let ready = draft.canStart && !starting && host != nil && down == nil
        return VStack(alignment: .leading, spacing: 6) {
            if let down { UnreachableBar(host: down).padding(.bottom, 2) }
            if let first = draft.problems.first, !starting {
                Text(first).font(.dot(12)).foregroundStyle(p.muted)
            }
            Button(action: start) {
                Text(starting ? "Starting the leader… up to 30 s" : "START QUEST ▶\u{FE0E}")
                    .font(.dot(18))
                    .foregroundStyle(ready ? p.bg : p.muted)
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .background(ready ? p.fg : p.rule, in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(PressStyle())
            .disabled(!ready)
            Text("No worktree; works on a branch only if you agree.").font(.mono(11)).foregroundStyle(p.muted)
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .readableColumn()
    }

    private func cancel() {
        if app.presentingNewQuest { app.presentingNewQuest = false } else { app.back() }
    }

    private func start() {
        guard let client = host?.client, let request = draft.request else { return }
        starting = true
        problem = nil
        Task {
            defer { starting = false }
            do {
                let started = try await client.startQuest(request)
                app.didStartQuest(started)
            } catch {
                let e = PocketError.from(error)
                problem = switch e.code {
                case "project_not_found": "\(request.project) is no longer in the backend's list."
                case "project_not_ready": "Claude stopped at a startup question in \(request.project). Start Claude there once on your computer and accept it, then try again."
                case "start_in_progress": "Another session is still starting. Try again in a moment."
                default: e.explanation(host: client.config.host, name: app.name(ofHost: client.config.host)).title
                }
            }
        }
    }
}
