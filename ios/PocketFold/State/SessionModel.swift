import Foundation
import Observation

/// One open chat. Messages live in memory only.
@MainActor @Observable
final class SessionModel {
    let agentID: String

    private(set) var messages: [Message] = [] {
        didSet { items = ChatItems.build(messages) }
    }
    private(set) var items: [ChatItem] = []
    private(set) var nextBefore: String?
    private(set) var hasLoaded = false
    private(set) var noHistory = false
    private(set) var error: PocketError?
    private(set) var loadingOlder = false

    init(agentID: String) {
        self.agentID = agentID
    }

    func loadLatest(_ client: APIClient) async {
        do {
            let page = try await client.messages(agentID)
            merge(page)
            noHistory = false
            error = nil
        } catch {
            let e = PocketError.from(error)
            if e.code == "no_transcript" { noHistory = true } else { self.error = e }
        }
        hasLoaded = true
    }

    func loadOlder(_ client: APIClient) async {
        guard let before = nextBefore, !loadingOlder else { return }
        loadingOlder = true
        defer { loadingOlder = false }
        do {
            let page = try await client.messages(agentID, before: before)
            let known = Set(messages.map(\.id))
            messages = page.messages.filter { !known.contains($0.id) } + messages
            nextBefore = page.nextBefore
        } catch {
            self.error = PocketError.from(error)
        }
    }

    func clear() {
        messages = []
        nextBefore = nil
        hasLoaded = false
    }

    private func merge(_ page: MessagePage) {
        let known = Set(messages.map(\.id))
        if !messages.isEmpty, page.messages.contains(where: { known.contains($0.id) }) {
            messages += page.messages.filter { !known.contains($0.id) }
        } else {
            messages = page.messages
            nextBefore = page.nextBefore
        }
    }
}

/// The answer screen for one waiting prompt.
@MainActor @Observable
final class AnswerModel {
    let agentID: String

    private(set) var pending: Pending?
    var selection: Answer?
    private(set) var notice: String?
    private(set) var gone = false
    private(set) var error: PocketError?
    private(set) var sending = false

    init(agentID: String) {
        self.agentID = agentID
    }

    func load(_ client: APIClient) async {
        do {
            let fresh = try await client.pending(agentID)
            if let old = pending, old.fingerprint != fresh.fingerprint { selection = nil }
            pending = fresh
            gone = false
            error = nil
        } catch {
            let e = PocketError.from(error)
            if e.code == "not_pending" { gone = true } else { self.error = e }
        }
    }

    /// Sends the selected answer. Returns true when the prompt was answered.
    func send(_ client: APIClient) async -> Bool {
        guard let pending, let selection, !sending else { return false }
        sending = true
        defer { sending = false }
        do {
            try await client.respond(agentID, RespondRequest(fingerprint: pending.fingerprint, answer: selection))
            return true
        } catch {
            let e = PocketError.from(error)
            switch e.code {
            case "prompt_changed":
                self.selection = nil
                notice = "The prompt changed. Check it again."
                await load(client)
            case "not_pending":
                gone = true
            default:
                self.error = e
            }
            return false
        }
    }
}
