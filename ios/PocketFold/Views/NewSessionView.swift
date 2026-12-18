import SwiftUI

/// Starting a Claude session in one of the backend's project folders: pick a project, optionally
/// write a first prompt, press Start. The folder list lives in the backend config; the app only
/// sends a key from it. New sessions always start in manual mode.
struct NewSessionView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p
    @State private var project: String?
    /// The computer it starts on; picked when there are two or more.
    @State private var hostID: String?
    @State private var prompt = ""
    @State private var starting = false
    @State private var problem: Problem?
    /// Started, but the first prompt didn't go through.
    @State private var unsent: Agent?
    @State private var attachments = Attachments()

    private var host: HostModel? { app.hosts.first { $0.config.host == hostID } }
    /// The picked computer, while it can't be reached: the bar shows and Start is off. The
    /// project, prompt and images stay for when it's back.
    private var down: HostModel? { host.flatMap { $0.unreachable ? $0 : nil } }

    private struct Problem: Equatable {
        let title: String
        let detail: String
    }

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: "New session", project: "starts in manual mode", onBack: { app.back() }) {
                EmptyView()
            }
            if let unsent {
                StateMessage(title: "The session started, but the first prompt didn't go through.",
                             detail: "Open it and send the prompt from the chat.",
                             action: ("OPEN SESSION", { app.didStart(unsent) }))
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        if app.hosts.count >= 2 {
                            ComputerBox(selection: $hostID, disabled: starting)
                        }
                        projectBox
                        promptBox
                        if let problem {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(problem.title).font(.dot(15))
                                Text(problem.detail).font(.dot(13)).foregroundStyle(p.muted)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .doubleBorder()
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 22)
                    .padding(.bottom, 12)
                    .readableColumn()
                }
                .scrollDismissesKeyboard(.interactively)
                startButton
            }
        }
        .foregroundStyle(p.fg)
        .task(id: hostID) {
            if hostID == nil { hostID = ComputerBox.preselect(app) }
            guard let host else { return }
            await host.loadProjects()
            if project == nil, let only = host.projects, only.count == 1 { project = only[0].key }
        }
        .onChange(of: hostID) { old, _ in
            // Another computer: its own folders, and images go to it, so the picked ones go.
            project = nil
            if old != nil { attachments.clear() }
        }
        .sensoryFeedback(.selection, trigger: project)
    }

    @ViewBuilder
    private var projectBox: some View {
        VStack(spacing: 0) {
            if host == nil {
                Text("Pick a computer first.").font(.dot(15)).foregroundStyle(p.muted).padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let projects = host?.projects {
                if projects.isEmpty {
                    Text("No project folders are set up. Add a [projects] table to the backend config on your computer.")
                        .font(.dot(14))
                        .foregroundStyle(p.muted)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(projects) { item in
                    projectRow(item, isLast: item.id == projects.last?.id)
                }
            } else {
                Text("Loading…").font(.dot(15)).foregroundStyle(p.muted).padding(14)
            }
        }
        .padding(.top, 8)
        .doubleBorder()
        .boxTag("PROJECT")
    }

    private func projectRow(_ item: Project, isLast: Bool) -> some View {
        let selected = project == item.key
        return Button { project = item.key } label: {
            HStack(spacing: 8) {
                Text("▶\u{FE0E}").font(.dot(16)).foregroundStyle(selected ? p.fg : .clear).frame(width: 16)
                Text(item.key).font(.mono(15, semibold: selected))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 52)
            .background(selected ? p.sel : .clear)
        }
        .buttonStyle(PressStyle())
        .disabled(starting)
        .overlay(alignment: .bottom) {
            if !isLast { Rectangle().fill(p.rule).frame(height: 1).padding(.horizontal, 8) }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var promptBox: some View {
        // The picture button left of the field, like the chat's composer; picked images under it.
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                PhotoButton(attachments: attachments, client: down == nil ? host?.client : nil)
                promptField
            }
            AttachmentStrip(attachments: attachments)
        }
    }

    private var promptField: some View {
        MessageField(placeholder: "Optional: what should Claude do first?", text: $prompt, lines: 3...8,
                     attachments: attachments, client: down == nil ? host?.client : nil,
                     accessibilityLabel: "First prompt, optional")
            .disabled(starting)
            .padding(.horizontal, 14)
            .padding(.top, 18)
            .padding(.bottom, 14)
            .doubleBorder()
            .boxTag("FIRST PROMPT")
    }

    private var startButton: some View {
        let ready = project != nil && !starting && !attachments.isBusy && down == nil
        return VStack(spacing: 8) {
            if let down { UnreachableBar(host: down) }
            Button(action: start) {
            Text(starting ? "Starting… up to 30 s" : "▶\u{FE0E} Start session")
                .font(.dot(18))
                .foregroundStyle(ready ? p.bg : p.muted)
                .frame(maxWidth: .infinity, minHeight: 60)
                .background(ready ? p.fg : p.rule, in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(PressStyle())
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!ready)
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .readableColumn()
    }

    private func start() {
        guard let client = host?.client, let project else { return }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let images = attachments.readyIDs
        starting = true
        problem = nil
        Task {
            defer { starting = false }
            do {
                let started = try await client.startAgent(project: project, prompt: text.isEmpty ? nil : text, images: images)
                attachments.clear()
                if (!text.isEmpty || !images.isEmpty) && !started.promptSent {
                    unsent = started.agent
                } else {
                    app.didStart(started.agent)
                }
            } catch {
                let e = PocketError.from(error)
                problem = explain(e, project: project, host: client.config.host)
                if e.code == "project_not_found" {
                    self.project = nil
                    await host?.loadProjects()
                }
            }
        }
    }

    private func explain(_ error: PocketError, project: String, host: String) -> Problem {
        switch error.code {
        case "project_not_ready":
            return Problem(
                title: "Claude stopped at a startup question in \(project).",
                detail: "Probably \"trust this folder\". Start Claude there once on your computer and accept it, then try again. The new tab was closed.")
        case "start_in_progress":
            return Problem(title: "Another session is still starting.", detail: "Try again in a moment.")
        case "project_not_found":
            return Problem(title: "\(project) is no longer in the backend's list.", detail: "The list has been reloaded.")
        case "bad_request", "payload_too_large":
            return Problem(title: "The backend refused the first prompt.", detail: "It may be too long. Try a shorter one, or start without it.")
        default:
            let e = error.explanation(host: host, name: app.name(ofHost: host))
            let detail = error.isUnreachable
                ? e.detail + " If it timed out, the session may still have started: check the home list."
                : e.detail
            return Problem(title: e.title, detail: detail)
        }
    }
}
