import Foundation
import ImageIO
import Observation
import UIKit
import UniformTypeIdentifiers

/// Gets a picked image ready for upload. Every image is re-encoded: the long side becomes at most
/// 2000 px, HEIC and other formats become JPEG (the backend and Claude can't read HEIC), and
/// metadata such as the photo's location is dropped on the way.
enum ImagePrep {
    static let maxSide = 2000
    static let maxBytes = 10_000_000

    struct Prepared: Sendable {
        let data: Data
        let contentType: String
    }

    enum Failure: Error, Equatable {
        case notAnImage, tooLarge
    }

    static func prepare(_ data: Data) throws -> Prepared {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxSide,
              ] as CFDictionary)
        else { throw Failure.notAnImage }

        // Screenshots stay PNG so text stays sharp; everything else becomes JPEG.
        let png = (CGImageSourceGetType(source) as String?) == UTType.png.identifier
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            out, (png ? UTType.png : UTType.jpeg).identifier as CFString, 1, nil)
        else { throw Failure.notAnImage }
        let options = png ? nil : [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else { throw Failure.notAnImage }
        guard out.length <= maxBytes else { throw Failure.tooLarge }
        return Prepared(data: out as Data, contentType: png ? "image/png" : "image/jpeg")
    }

    /// A small preview for the composer.
    static func thumbnail(_ data: Data, side: Int = 160) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: side,
              ] as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }
}

/// Images picked for the next prompt. Each one uploads as soon as it is picked; the prompt then
/// sends the ids. At most five, as the backend allows.
@MainActor @Observable
final class Attachments {
    enum State: Equatable {
        /// Getting the image from Photos or Files (Photos may first download it from iCloud) and
        /// preparing it.
        case loading
        case uploading(Double)
        case ready(id: String)
        case failed(String)
    }

    struct Item: Identifiable {
        let id = UUID()
        var thumbnail: UIImage?
        var state: State
    }

    static let limit = 5

    private(set) var items: [Item] = []

    var canAdd: Bool { items.count < Self.limit }
    var isBusy: Bool {
        items.contains {
            switch $0.state {
            case .loading, .uploading: true
            case .ready, .failed: false
            }
        }
    }
    var readyIDs: [String] {
        items.compactMap { if case .ready(let id) = $0.state { id } else { nil } }
    }

    /// One line on what is still happening, for under the thumbnails.
    var activity: String? {
        if items.contains(where: { $0.state == .loading }) { return "Getting the image ready…" }
        let uploads = items.compactMap { if case .uploading(let f) = $0.state { f } else { nil } }
        guard !uploads.isEmpty else { return nil }
        let done = Int((uploads.reduce(0, +) / Double(uploads.count) * 100).rounded())
        return "Uploading… \(done)%"
    }

    /// Shows a placeholder at once, then loads, prepares and uploads the image in the background.
    func add(client: APIClient, load: @escaping @Sendable () async throws -> Data) {
        guard canAdd else { return }
        let item = Item(thumbnail: nil, state: .loading)
        items.append(item)
        Task {
            let state: State
            do {
                let data = try await load()
                let (prepared, thumbnail) = try await Task.detached {
                    let prepared = try ImagePrep.prepare(data)
                    return (prepared, ImagePrep.thumbnail(prepared.data))
                }.value
                guard update(item.id, { $0.thumbnail = thumbnail; $0.state = .uploading(0) }) else { return }
                let id = try await client.uploadImage(prepared.data, contentType: prepared.contentType) { fraction in
                    Task { @MainActor in
                        self.update(item.id) { if case .uploading = $0.state { $0.state = .uploading(fraction) } }
                    }
                }
                state = .ready(id: id)
            } catch let failure as ImagePrep.Failure {
                state = .failed(failure == .tooLarge ? "Too large, even scaled down." : "Not an image Pocket can send.")
            } catch {
                let e = PocketError.from(error)
                let reason: String = switch e.code {
                case "payload_too_large", "http_413": "Over 10 MB."
                case "bad_request": "The PC refused this image."
                case DemoBackend.noPhotosCode: "Photos aren't sent in the demo."
                case "upstream", "http_502": "Image uploads are off on \(client.config.shortName)."
                default: e.explanation(host: client.config.host).title
                }
                state = .failed(reason)
            }
            // Removed meanwhile: the backend deletes unsent uploads after an hour.
            update(item.id) { $0.state = state }
        }
    }

    /// Images pasted into a message field: each goes the same way as a picked one.
    func add(pasted providers: [NSItemProvider], client: APIClient) {
        for provider in providers.prefix(Self.limit - items.count) {
            let box = ProviderBox(provider: provider)
            add(client: client) { try await box.imageData() }
        }
    }

    /// Changes an item if it is still there.
    @discardableResult
    private func update(_ id: UUID, _ change: (inout Item) -> Void) -> Bool {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return false }
        change(&items[i])
        return true
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
    }

    func clear() {
        items = []
    }
}

/// The upload paths the backend appends to a prompt, shown as image chips in the chat instead.
enum ImageRefs {
    private static let pattern = try! NSRegularExpression(
        pattern: #"\(?Image: \S*/pocketfold/uploads/[^\s)]+\)?"#)

    /// The message text without its upload paths, and how many images it had.
    static func split(_ text: String) -> (text: String, images: Int) {
        let range = NSRange(text.startIndex..., in: text)
        let count = pattern.numberOfMatches(in: text, range: range)
        guard count > 0 else { return (text, 0) }
        let stripped = pattern.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        return (stripped.trimmingCharacters(in: .whitespacesAndNewlines), count)
    }

    static func isUpload(_ path: String?) -> Bool {
        path?.contains("/pocketfold/uploads/") == true
    }
}

/// A pasted item, handed to the background load. The provider is only used from there.
private struct ProviderBox: @unchecked Sendable {
    let provider: NSItemProvider

    /// The image as the clipboard holds it (a screenshot stays PNG), in its first image type.
    func imageData() async throws -> Data {
        guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true })
        else { throw ImagePrep.Failure.notAnImage }
        return try await withCheckedThrowingContinuation { done in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, error in
                if let data { done.resume(returning: data) } else { done.resume(throwing: error ?? ImagePrep.Failure.notAnImage) }
            }
        }
    }
}
