import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The composer's photo button: pick from Photos or Files. Both pickers run outside the app, so
/// Pocket needs no access to the photo library. Images go to `client`: the computer of the
/// session they're for, or the one a new session or quest starts on.
struct PhotoButton: View {
    @Environment(\.palette) private var p
    let attachments: Attachments
    let client: APIClient?
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var picked: [PhotosPickerItem] = []

    var body: some View {
        Menu {
            Button("Photos") { showPhotos = true }
            Button("Files") { showFiles = true }
        } label: {
            PixelArt(rows: Self.icon, colors: ["#": p.fg, "o": p.muted], pixel: 2.5)
                .frame(width: 48, height: 52)
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(p.border, lineWidth: 2) }
                .opacity(attachments.canAdd && client != nil ? 1 : 0.4)
        }
        .disabled(!attachments.canAdd || client == nil)
        .accessibilityLabel("Add image")
        .photosPicker(isPresented: $showPhotos, selection: $picked,
                      maxSelectionCount: Attachments.limit - attachments.items.count, matching: .images)
        .onChange(of: picked) { _, items in
            guard !items.isEmpty, let client else { return }
            picked = []
            for item in items {
                attachments.add(client: client) {
                    guard let data = try await item.loadTransferable(type: Data.self) else {
                        throw ImagePrep.Failure.notAnImage
                    }
                    return data
                }
            }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            guard let client, case .success(let urls) = result else { return }
            for url in urls.prefix(Attachments.limit - attachments.items.count) {
                attachments.add(client: client) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try Data(contentsOf: url)
                }
            }
        }
    }

    private static let icon = [
        "##########",
        "#......oo#",
        "#......oo#",
        "#..#.....#",
        "#.###..#.#",
        "#######..#",
        "##########",
    ]
}

/// Thumbnails of the picked images, each with a remove button, until the prompt is sent.
struct AttachmentStrip: View {
    @Environment(\.palette) private var p
    let attachments: Attachments

    var body: some View {
        if !attachments.items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(attachments.items) { item in thumb(item) }
                    }
                    .padding(.top, 8)
                    .padding(.trailing, 8)
                }
                if let activity = attachments.activity {
                    Text(activity).font(.dot(12)).foregroundStyle(p.muted)
                }
                ForEach(attachments.items) { item in
                    if case .failed(let reason) = item.state {
                        Text(reason).font(.dot(12)).foregroundStyle(p.muted)
                    }
                }
            }
        }
    }

    private func thumb(_ item: Attachments.Item) -> some View {
        ZStack {
            if let image = item.thumbnail {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                p.panel
            }
            switch item.state {
            case .loading:
                LoadingDots()
            case .uploading(let fraction):
                p.bg.opacity(0.45)
                VStack {
                    Spacer()
                    GeometryReader { geo in
                        Rectangle().fill(p.fg).frame(width: max(4, geo.size.width * fraction))
                    }
                    .frame(height: 5)
                    .background(p.bg.opacity(0.8))
                }
            case .failed:
                p.bg.opacity(0.7)
                Text("ERR").font(.dot(12)).foregroundStyle(p.fg)
            case .ready:
                EmptyView()
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(p.border, lineWidth: 2) }
        .overlay(alignment: .topTrailing) {
            Button { attachments.remove(item.id) } label: {
                Text("×").font(.dot(14)).foregroundStyle(p.bg)
                    .frame(width: 22, height: 22)
                    .background(p.fg, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .offset(x: 16, y: -16)
            .accessibilityLabel("Remove image")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label(item.state))
    }

    private func label(_ state: Attachments.State) -> String {
        switch state {
        case .loading: "Image, loading"
        case .uploading(let fraction): "Image, uploading, \(Int(fraction * 100)) percent"
        case .ready: "Image, ready"
        case .failed(let reason): "Image, failed: \(reason)"
        }
    }
}

/// Three dots filling in turn while an image is fetched and prepared.
private struct LoadingDots: View {
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.3)) { context in
            let step = reduceMotion ? 3 : Int(context.date.timeIntervalSinceReferenceDate / 0.3) % 4
            Text(String(repeating: "▪", count: step) + String(repeating: "·", count: 3 - step))
                .font(.dot(14))
                .foregroundStyle(p.fg)
        }
    }
}

/// An image the user sent, shown in their chat bubble instead of its upload path.
struct ImageChip: View {
    @Environment(\.palette) private var p

    var body: some View {
        HStack(spacing: 5) {
            PixelArt(rows: ["#####", "#..o#", "#.#.#", "#####"], colors: ["#": p.bg, "o": p.bg], pixel: 2)
            Text("IMAGE").font(.dot(12))
        }
        .foregroundStyle(p.bg)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(p.bg, lineWidth: 1.5) }
        .accessibilityElement()
        .accessibilityLabel("Image")
    }
}
