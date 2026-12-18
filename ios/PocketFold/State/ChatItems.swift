import Foundation

/// A tool call and its result, shown as one row.
struct ToolRow: Identifiable, Equatable, Sendable {
    /// The call's message id, or the result's when the call isn't loaded.
    let id: String
    let tool: String
    let summary: String
    var resultID: String?
    var preview: String?
    var isError = false

    var hasResult: Bool { resultID != nil }

    /// Short label for the tool column.
    var label: String { Self.label(tool) }

    static func label(_ tool: String) -> String {
        switch tool {
        case "AskUserQuestion": "ASK"
        case "WebFetch": "FETCH"
        case "WebSearch": "SEARCH"
        case "MultiEdit", "NotebookEdit": "EDIT"
        case "TodoWrite": "TODO"
        case "Task", "Agent": "AGENT"
        case "ExitPlanMode": "PLAN"
        default: tool.hasPrefix("mcp__") ? "MCP" : tool.uppercased()
        }
    }

    var previewLine: String? {
        preview?.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }
}

enum ChatItem: Identifiable, Equatable, Sendable {
    case user(id: String, text: String)
    case assistant(id: String, text: String)
    case tools(id: String, rows: [ToolRow])
    case divider(id: String)

    var id: String {
        switch self {
        case .user(let id, _), .assistant(let id, _), .tools(let id, _), .divider(let id): id
        }
    }
}

enum ChatItems {
    /// Turns the flat message list into chat items. Consecutive tool calls form one block; each
    /// result is merged into the call with the same `call_id`, or, from backends without
    /// `call_id`, into the oldest unanswered call of the same tool.
    static func build(_ messages: [Message]) -> [ChatItem] {
        var items: [ChatItem] = []
        var block: [ToolRow] = []
        var blockID: String?
        // Unanswered calls per tool. `item` is nil while the call sits in the open block.
        struct Ref { var item: Int?; let row: Int; let callID: String? }
        var open: [String: [Ref]] = [:]

        func closeBlock() {
            guard let id = blockID else { return }
            let itemIndex = items.count
            items.append(.tools(id: id, rows: block))
            for (tool, refs) in open {
                open[tool] = refs.map { Ref(item: $0.item ?? itemIndex, row: $0.row, callID: $0.callID) }
            }
            block = []
            blockID = nil
        }

        func match(callID: String?, tool: String) -> (key: String, index: Int)? {
            if let callID {
                for (key, refs) in open {
                    if let i = refs.firstIndex(where: { $0.callID == callID }) { return (key, i) }
                }
                return nil
            }
            return open[tool]?.isEmpty == false ? (tool, 0) : nil
        }

        for message in messages {
            switch message.body {
            case .userText(let text):
                closeBlock()
                items.append(.user(id: message.id, text: text))
            case .assistantText(let text):
                closeBlock()
                items.append(.assistant(id: message.id, text: text))
            case .compactionDivider:
                closeBlock()
                items.append(.divider(id: message.id))
            case .toolCall(let tool, let summary, let callID):
                if blockID == nil { blockID = message.id }
                block.append(ToolRow(id: message.id, tool: tool, summary: summary))
                open[tool, default: []].append(Ref(item: nil, row: block.count - 1, callID: callID))
            case .toolResult(let tool, let preview, _, let isError, let callID):
                if let found = match(callID: callID, tool: tool) {
                    let ref = open[found.key]!.remove(at: found.index)
                    let fill = { (row: inout ToolRow) in
                        row.resultID = message.id
                        row.preview = preview
                        row.isError = isError
                    }
                    if let itemIndex = ref.item, case .tools(let id, var rows) = items[itemIndex] {
                        fill(&rows[ref.row])
                        items[itemIndex] = .tools(id: id, rows: rows)
                    } else {
                        fill(&block[ref.row])
                    }
                } else {
                    // Result whose call is on an older page.
                    if blockID == nil { blockID = message.id }
                    block.append(ToolRow(
                        id: message.id, tool: tool, summary: "", resultID: message.id,
                        preview: preview, isError: isError))
                }
            case .unknown:
                continue
            }
        }
        closeBlock()
        return items
    }

    /// Rows to show for a block: more than 5 collapse to the first 2, a "more" marker and the last.
    static func visibleRows(_ rows: [ToolRow], expanded: Bool) -> (head: [ToolRow], hidden: Int, tail: [ToolRow]) {
        guard rows.count > 5, !expanded else { return (rows, 0, []) }
        return (Array(rows.prefix(2)), rows.count - 3, [rows[rows.count - 1]])
    }
}
