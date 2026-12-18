import ServiceManagement

/// Whether macOS opens Pocket at login. Behind a protocol so tests and the Debug screens don't
/// touch this Mac's login items.
@MainActor
protocol LoginItem: AnyObject {
    var isOn: Bool { get }
    func set(_ on: Bool) throws
}

final class SystemLoginItem: LoginItem {
    /// The user switched it off in System Settings, and only they can switch it on again there.
    private struct NeedsApproval: LocalizedError {
        var errorDescription: String? {
            "macOS keeps it off. Switch Pocket on in System Settings, under General, Login Items."
        }
    }

    private let item = SMAppService.mainApp
    var isOn: Bool { item.status == .enabled }

    func set(_ on: Bool) throws {
        if on {
            guard !isOn else { return }
            do { try item.register() } catch where item.status != .requiresApproval { throw error }
            if item.status == .requiresApproval { throw NeedsApproval() }
        } else if isOn || item.status == .requiresApproval {
            try item.unregister()
        }
    }
}

/// Remembers it and does nothing (Debug screens, `-readOnly`, tests).
final class MemoryLoginItem: LoginItem {
    private(set) var isOn: Bool
    init(isOn: Bool = false) { self.isOn = isOn }
    func set(_ on: Bool) { isOn = on }
}
