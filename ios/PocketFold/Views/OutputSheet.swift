import SwiftUI
import UniformTypeIdentifiers

/// Full (redacted) tool output, fetched when the sheet opens and dropped when it closes.
struct OutputSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    let agentID: String
    let row: ToolRow
    @State private var text: String?
    @State private var problem: String?
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.label).font(.dot(15))
                    Text(row.summary).font(.mono(12)).foregroundStyle(p.muted).lineLimit(2)
                }
                Spacer()
                if text != nil {
                    Button(copied ? "COPIED" : "COPY", action: copy)
                        .font(.dot(14))
                        .frame(minWidth: 64, minHeight: 44)
                        .buttonStyle(PressStyle())
                }
                Button("CLOSE") { dismiss() }
                    .font(.dot(14))
                    .frame(minWidth: 64, minHeight: 44)
                    .buttonStyle(PressStyle())
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .overlay(alignment: .bottom) { Rectangle().fill(p.rule).frame(height: 2) }

            if let text {
                ScrollView([.vertical, .horizontal]) {
                    Text(text)
                        .font(.mono(12))
                        .textSelection(.enabled)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if let problem {
                StateMessage(title: problem, detail: nil)
                Spacer()
            } else {
                Spacer()
                Text("Loading…").font(.dot(15)).foregroundStyle(p.muted).frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .foregroundStyle(p.fg)
        .background(p.bg)
        .presentationDragIndicator(.visible)
        .task {
            guard let client = app.client(for: agentID), let id = row.resultID else { return }
            do {
                text = try await client.fullOutput(agentID, message: id).text
            } catch {
                problem = PocketError.from(error).explanation(host: client.config.host, name: app.name(ofHost: client.config.host)).title
            }
        }
        .onDisappear { text = nil }
    }

    /// Local-only and expiring: tool output can contain secrets, so it never syncs to other
    /// devices and leaves the clipboard after a minute.
    private func copy() {
        guard let text else { return }
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: text]],
            options: [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(60)])
        copied = true
    }
}
