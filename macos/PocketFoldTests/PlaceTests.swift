import Foundation
import Testing
@testable import PocketFold

struct PlaceTests {
    private let inApp = "/Pocket Fold.app/Contents/MacOS/pocketfold"
    private func mustMove(_ folder: String, setupIn: String? = nil) -> Bool {
        Place.mustMove(
            program: URL(filePath: folder + inApp), setupProgram: setupIn.map { $0 + inApp },
            home: URL(filePath: "/Users/you", directoryHint: .isDirectory))
    }

    @Test(arguments: [
        "/private/var/folders/q7/abc/T/AppTranslocation/C74032DE-2E81/d",
        "/Volumes/Pocket Fold", "/Volumes/Pocket Fold 0.2", "/Volumes/Extern/Applications",
        "/Users/you/Downloads", "/Users/you/Downloads/Pocket Fold", "/Users/you/Desktop",
    ])
    func placesThatGoAway(_ folder: String) {
        #expect(mustMove(folder))
        // Setup done elsewhere says nothing about this copy.
        #expect(mustMove(folder, setupIn: "/Applications"))
        #expect(!mustMove(folder, setupIn: folder))
    }

    @Test(arguments: [
        "/Applications", "/Applications/Tools", "/Users/you/Applications", "/Users/you/Downloads-old",
        "/Users/you/code/Desktop", "/Users/other/Downloads", "/Users/you/code/macos/build/Build/Products/Debug",
    ])
    func placesThatStay(_ folder: String) {
        #expect(!mustMove(folder))
    }
}
