import SwiftUI

struct WhoStep: View {
    @Bindable var model: SetupModel

    var body: some View {
        if let form = Binding($model.form) {
            WhoFields(form: form, error: model.whoError)
                .disabled(model.isSaving)
        }
    }
}

private struct WhoFields: View {
    @Environment(\.palette) private var p
    @Binding var form: WhoForm
    let error: (field: WhoForm.Field, message: String)?

    @State private var isAdding = false
    @State private var newLogin = ""
    @State private var hasMoreFolders = false
    @FocusState private var addFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            problem(.other)

            FieldLabel(text: "PHONES SIGNED IN TO TAILSCALE AS")
            VStack(alignment: .leading, spacing: 10) {
                ForEach($form.logins) { $login in
                    Toggle(isOn: $login.allowed) {
                        row(login.login, note: login.isThisMac ? "this Mac's account" : nil)
                    }
                    .toggleStyle(TickStyle())
                }
                if isAdding {
                    TextField("", text: $newLogin, prompt: Text("name@example.com").foregroundStyle(p.muted))
                        .textFieldStyle(.plain)
                        .font(.mono(13))
                        .focused($addFocused)
                        .padding(.leading, 26)
                        .accessibilityLabel("Another account")
                        .onSubmit(add)
                        .onChange(of: addFocused) { _, focused in if !focused { add() } }
                        .onAppear { addFocused = true }
                } else {
                    QuietButton(title: "+ Add another account") { isAdding = true }.padding(.leading, 26)
                }
            }
            .box()
            problem(.logins)

            FieldLabel(text: "THIS MAC'S NAME IN THE APP")
            TextField("", text: $form.name)
                .textFieldStyle(.plain)
                .font(.mono(15))
                .padding(.horizontal, 14)
                .frame(minHeight: 40)
                .doubleBorder()
                .accessibilityLabel("This Mac's name in the app")
            problem(.name)

            FieldLabel(text: "START NEW SESSIONS FROM THE PHONE (OPTIONAL)")
            Muted("Pocket shows every Claude Code session on this Mac either way. Tick the folders where your phone may also start new ones.")
            VStack(alignment: .leading, spacing: 10) {
                FolderList(folders: $form.folders, hasMore: $hasMoreFolders)
                HStack {
                    QuietButton(title: "+ Choose a folder…") {
                        for url in Opener.chooseFolders() { form.addFolder(url) }
                    }
                    Spacer()
                    if hasMoreFolders { Muted("▼\u{FE0E} scroll for more", size: 12) }
                }
            }
            .box()
            problem(.folders)
        }
    }

    private func add() {
        form.addLogin(newLogin)
        newLogin = ""
        isAdding = false
    }

    private func row(_ text: String, note: String?) -> some View {
        NotedRow(text: text, note: note)
    }

    /// The backend's sentence under the field it belongs to.
    @ViewBuilder private func problem(_ field: WhoForm.Field) -> some View {
        if let error, error.field == field {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("!")
                Text(error.message).wrapping()
            }
            .font(.dot(13))
            .foregroundStyle(p.bg)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(p.fg, in: RoundedRectangle(cornerRadius: 2))
        }
    }
}

private struct NotedRow: View {
    @Environment(\.palette) private var p
    let text: String
    let note: String?

    var body: some View {
        HStack(spacing: 10) {
            Text(text).font(.mono(13)).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let note { Text(note).font(.dot(12)).foregroundStyle(p.muted) }
        }
    }
}

/// The folders, scrolling inside their box. The height leaves room in the window for a second
/// account and an error, and cuts a row in half, so the list is seen to go on.
private struct FolderList: View {
    @Environment(\.palette) private var p
    @Binding var folders: [WhoForm.Folder]
    /// There are rows below the ones that show.
    @Binding var hasMore: Bool

    private static let row: CGFloat = 18
    private static let gap: CGFloat = 9
    private static let rowsShown: CGFloat = 4.5

    var body: some View {
        ScrollViewReader { list in
            ScrollView {
                VStack(alignment: .leading, spacing: Self.gap) {
                    ForEach($folders) { $folder in
                        Toggle(isOn: $folder.ticked) { NotedRow(text: folder.display, note: folder.ago) }
                            .toggleStyle(TickStyle())
                            .frame(height: Self.row)
                            .id(folder.id)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: height)
            .overlay(alignment: .bottom) {
                if hasMore {
                    LinearGradient(colors: [p.panel.opacity(0), p.panel], startPoint: .top, endPoint: .bottom)
                        .frame(height: 18)
                        .allowsHitTesting(false)
                }
            }
            .onScrollGeometryChange(for: Bool.self) {
                $0.contentSize.height - $0.visibleRect.maxY > 1
            } action: { _, more in
                hasMore = more
            }
            // A folder just chosen comes last.
            .onChange(of: folders.count) { _, _ in
                if let last = folders.last { list.scrollTo(last.id) }
            }
        }
    }

    private var height: CGFloat {
        let rows = CGFloat(folders.count)
        guard rows > Self.rowsShown else { return max(0, rows * (Self.row + Self.gap) - Self.gap) }
        return Self.rowsShown * Self.row + Self.rowsShown.rounded(.down) * Self.gap
    }
}
