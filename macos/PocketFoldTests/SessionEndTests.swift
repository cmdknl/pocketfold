import CoreServices
import Foundation
import Testing
@testable import PocketFold

struct SessionEndTests {
    private func event(_ id: AEEventID, why: OSType? = nil, asType: Bool = false) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: id, targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        if let why {
            event.setParam(
                asType ? NSAppleEventDescriptor(typeCode: why) : NSAppleEventDescriptor(enumCode: why),
                forKeyword: AEKeyword(kAEQuitReason))
        }
        return event
    }

    /// The menu and ⌘Q (no event), the Dock (no reason), and quitting all apps.
    @Test func aQuitByTheUser() {
        #expect(!SessionEnd.isReason(for: nil))
        #expect(!SessionEnd.isReason(for: event(kAEQuitApplication)))
        #expect(!SessionEnd.isReason(for: event(kAEQuitApplication, why: kAEQuitAll)))
        #expect(!SessionEnd.isReason(for: event(kAEReopenApplication, why: kAEReallyLogOut)))
    }

    @Test(arguments: [
        kAELogOut, kAEReallyLogOut, kAEShutDown, kAERestart, kAEShowRestartDialog, kAEShowShutdownDialog,
    ], [false, true])
    func theSessionEnds(why: OSType, asType: Bool) {
        #expect(SessionEnd.isReason(for: event(kAEQuitApplication, why: why, asType: asType)))
    }
}
