import AppKit
import Observation

/// The menu bar icon and its menu, a normal macOS one, drawn from `MenuContent`.
@MainActor
final class StatusItem: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let model: AppModel
    private let perform: (MenuContent.Action) -> Void
    private var shown: MenuContent?
    private var actions: [MenuContent.Action] = []

    init(model: AppModel, perform: @escaping (MenuContent.Action) -> Void) {
        self.model = model
        self.perform = perform
        super.init()
        let menu = NSMenu()
        menu.autoenablesItems = false
        item.menu = menu
        follow()
    }

    /// Draws now and again after each change.
    private func follow() {
        let content = withObservationTracking {
            model.menu
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        if content != shown { draw(content) }
    }

    private func draw(_ content: MenuContent) {
        if shown?.icon != content.icon { item.button?.image = MenuBarIcon.image(content.icon) }
        shown = content
        actions = []
        // macOS indents every item when one of them has a tick.
        let hasTick = content.entries.contains { if case .item(_, _, let tick, _) = $0 { tick != .none } else { false } }
        item.menu?.items = content.entries.map { menuItem($0, indent: hasTick ? 28 : 16) }
    }

    private func menuItem(_ entry: MenuContent.Entry, indent: CGFloat) -> NSMenuItem {
        switch entry {
        case .separator: return .separator()
        case .title(let text):
            return line(
                text, font: .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold), color: .labelColor, indent: indent)
        case .detail(let text):
            return line(
                text, font: .systemFont(ofSize: NSFont.smallSystemFontSize), color: .labelColor.withAlphaComponent(0.7),
                indent: indent)
        case .item(let action, let title, let tick, let enabled):
            let item = NSMenuItem(title: title, action: #selector(clicked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = actions.count
            item.state = switch tick {
            case .none: .off
            case .on: .on
            case .mixed: .mixed
            }
            item.isEnabled = enabled
            actions.append(action)
            return item
        }
    }

    /// Text that isn't clicked, wrapped at the menu's width.
    private func line(_ text: String, font: NSFont, color: NSColor, indent: CGFloat) -> NSMenuItem {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = font
        label.textColor = color
        label.isSelectable = false
        label.preferredMaxLayoutWidth = 230
        let size = label.intrinsicContentSize
        let view = NSView(frame: NSRect(x: 0, y: 0, width: indent + 246, height: size.height + 4))
        label.frame = NSRect(x: indent, y: 2, width: 234, height: size.height)
        view.addSubview(label)
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.view = view
        return item
    }

    @objc private func clicked(_ sender: NSMenuItem) {
        guard actions.indices.contains(sender.tag) else { return }
        perform(actions[sender.tag])
    }

    #if DEBUG
    func openMenu() { item.button?.performClick(nil) }
    #endif
}
