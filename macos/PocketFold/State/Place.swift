import Foundation

/// Where the app runs from. The service runs the program inside the app, so setup must not be done
/// from a place that goes away.
enum Place {
    /// Whether Pocket has to be moved before anything else. `program` is the backend inside this
    /// copy of the app; `setupProgram` the one setup was last done with.
    static func mustMove(program: URL, setupProgram: String?, home: URL) -> Bool {
        if program.path == setupProgram { return false }
        let parts = program.pathComponents
        // macOS runs a downloaded app that nobody moved yet from a random, temporary path.
        if parts.contains("AppTranslocation") { return true }
        // A disk image, or a disk that may not be there at login.
        if parts.starts(with: ["/", "Volumes"]) { return true }
        // Where downloads land and get cleaned up.
        return ["Downloads", "Desktop"].contains { parts.starts(with: home.appending(path: $0).pathComponents) }
    }
}
