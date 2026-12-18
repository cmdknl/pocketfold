import CoreServices
import Foundation

/// Tells a quit by the user from macOS closing every app because the session ends.
enum SessionEnd {
    private static let reasons = [
        kAELogOut, kAEReallyLogOut, kAEShutDown, kAERestart, kAEShowRestartDialog, kAEShowShutdownDialog,
    ]

    /// `event` is the Apple event being handled. The Dock sends a quit without a reason, and "Quit
    /// Pocket" and ⌘Q send none at all.
    static func isReason(for event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventID == AEEventID(kAEQuitApplication) else { return false }
        let key = AEKeyword(kAEQuitReason)
        guard let why = event.paramDescriptor(forKeyword: key) ?? event.attributeDescriptor(forKeyword: key)
        else { return false }
        return reasons.contains(why.enumCodeValue) || reasons.contains(why.typeCodeValue)
    }
}
