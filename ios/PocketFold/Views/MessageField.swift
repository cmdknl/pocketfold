import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// What a paste into a message field does, from what the clipboard holds. Images are attached
/// as if picked with the image button, as many as still fit; text is pasted as always. A clipboard
/// with both does both.
struct PastePlan: Equatable {
    var images: Int
    var text: Bool

    /// `slots`: how many more images fit (0 when full, or with no computer to send them to).
    init(images: Int, hasText: Bool, slots: Int) {
        self.images = max(0, min(images, slots))
        self.text = hasText
    }

    /// Paste is offered when it would do something.
    var offersPaste: Bool { images > 0 || text }
}

/// The multi-line field of the chat composer and the New session prompt: a text view that also
/// takes images from the clipboard (long-press ▸ Paste, ⌘V). Grows with its text over `lines`,
/// then scrolls. Nothing on the clipboard is read until you paste.
struct MessageField: View {
    @Environment(\.palette) private var p
    let placeholder: String
    @Binding var text: String
    var lines: ClosedRange<Int>
    let attachments: Attachments
    /// Where pasted images go: the same computer the image button sends to.
    let client: APIClient?
    var accessibilityLabel: String

    var body: some View {
        PasteTextView(text: $text, lines: lines, accessibilityLabel: accessibilityLabel,
                      color: UIColor(p.fg), muted: UIColor(p.muted),
                      slots: { client == nil ? 0 : Attachments.limit - attachments.items.count },
                      paste: { providers in
                          guard let client else { return }
                          attachments.add(pasted: providers, client: client)
                      })
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholder)
                        .font(.dot(16))
                        .foregroundStyle(Color(uiColor: .placeholderText))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

private struct PasteTextView: UIViewRepresentable {
    @Binding var text: String
    let lines: ClosedRange<Int>
    let accessibilityLabel: String
    let color: UIColor
    let muted: UIColor
    let slots: () -> Int
    let paste: ([NSItemProvider]) -> Void

    static var font: UIFont {
        let base = UIFont(name: "DotGothic16-Regular", size: 16) ?? .systemFont(ofSize: 16)
        return UIFontMetrics(forTextStyle: .body).scaledFont(for: base)
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> ImagePasteTextView {
        let view = ImagePasteTextView()
        view.delegate = context.coordinator
        view.font = Self.font
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        // Prompts often hold commands, paths and code.
        view.autocapitalizationType = .none
        view.autocorrectionType = .no
        view.allowsEditingTextAttributes = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: ImagePasteTextView, context: Context) {
        context.coordinator.text = $text
        if view.text != text { view.text = text }
        let enabled = context.environment.isEnabled
        view.isEditable = enabled
        view.textColor = enabled ? color : muted
        view.tintColor = color
        view.accessibilityLabel = accessibilityLabel
        view.slots = slots
        view.onPaste = paste
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: ImagePasteTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let line = (view.font ?? Self.font).lineHeight
        let fit = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let lowest = (line * CGFloat(lines.lowerBound)).rounded(.up)
        let highest = (line * CGFloat(lines.upperBound)).rounded(.up)
        return CGSize(width: width, height: min(max(fit, lowest), highest))
    }

    @MainActor final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }

        func textViewDidChange(_ view: UITextView) {
            text.wrappedValue = view.text
        }
    }
}

final class ImagePasteTextView: UITextView {
    var slots: () -> Int = { 0 }
    var onPaste: ([NSItemProvider]) -> Void = { _ in }

    /// `hasImages` and `hasStrings` only say what kinds are there: asking them shows no
    /// "Allow Paste?". The contents are read in `paste(_:)`, which only you start.
    private func plan() -> PastePlan {
        let board = UIPasteboard.general
        return PastePlan(images: board.hasImages ? Attachments.limit : 0, hasText: board.hasStrings, slots: slots())
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), isEditable, plan().images > 0 { return true }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        let plan = plan()
        guard isEditable, plan.images > 0 else { return super.paste(sender) }
        let images = UIPasteboard.general.itemProviders
            .filter { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
            .prefix(plan.images)
        onPaste(Array(images))
        if plan.text { super.paste(sender) }
    }
}
