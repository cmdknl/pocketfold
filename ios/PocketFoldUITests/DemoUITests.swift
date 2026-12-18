import XCTest

/// Drives the built-in demo the way App Review would, in whichever configuration the scheme builds
/// (PocketFoldUI tests Release by default). Screenshots go to the folder in `SHOTS_DIR` when set
/// (`TEST_RUNNER_SHOTS_DIR=… xcodebuild test …`), and to the test result either way. Needs a
/// simulator where the app has no computer added.
@MainActor
final class DemoUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    /// Welcome, the demo's Home, answering, sending, a photo, a pairing link, Settings ▸
    /// Computers, END DEMO, and that quitting forgets it.
    func testDemoWalkthrough() throws {
        app.launch()
        let tryDemo = app.buttons["No computer at hand? Try the demo ▸"]
        XCTAssertTrue(tryDemo.waitForExistence(timeout: 10), "Welcome shows the demo line")
        tryDemo.scrollIntoView(in: app)
        shot("01-welcome")

        tryDemo.tap()
        XCTAssertTrue(text("Made-up sessions on two made-up computers. Nothing is sent anywhere.").waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Demo, not connected to a computer"].exists, "the header says DEMO")
        XCTAssertFalse(app.staticTexts["LINK"].exists)
        shot("02-demo-home")

        // Answering the waiting prompt.
        let answerNext = app.buttons.containing(label: "Answer next").firstMatch
        XCTAssertTrue(answerNext.waitForExistence(timeout: 10))
        answerNext.tap()
        let yes = app.buttons.containing(label: "1. Yes").firstMatch
        XCTAssertTrue(yes.waitForExistence(timeout: 10))
        shot("03-answer")
        yes.tap()
        app.buttons["Send answer"].tap()
        XCTAssertTrue(answerNext.waitForNonExistence(timeout: 10), "nothing waits after the answer")
        shot("04-answered")

        // Sending a message.
        openSession("Plant care page layout")
        let field = app.textViews["Message"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Hello from the demo")
        app.buttons["Send"].tap()
        let reply = text("In the demo Claude doesn't answer. On your own computer it would carry on here.")
        XCTAssertTrue(reply.waitForExistence(timeout: 10))
        // At the bottom, with the keyboard up: the chat follows to the reply, above the composer.
        XCTAssertTrue(waitUntil { reply.isHittable && reply.frame.maxY <= field.frame.minY + 1 },
                      "the reply shows above the composer, not under it")
        shot("05-sent")

        // Scrolled up to read: a new message comes in below and the view stays where it was.
        // The keyboard stays up: the drag stays in the chat, clear of it.
        field.typeText("Second hello")
        func inView(_ e: XCUIElement) -> Bool { e.exists && e.isHittable && e.frame.maxY < field.frame.minY }
        let chatTop = field.frame.minY * 0.3
        for _ in 0..<12 where inView(reply) {
            // Drag the chat down a little and slowly (no flick), as a reader would to see what
            // came before, until the newest reply is out of view.
            let from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: field.frame.midX, dy: chatTop))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 120)),
                       withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        XCTAssertFalse(inView(reply), "scrolled up, past the newest reply")
        // Something they are reading: the message just sent, or the one before it.
        let reading = [text("Hello from the demo"), text("Nice. Does it still look right in landscape?")].first(where: inView)
        XCTAssertNotNil(reading)
        let readingAt = reading?.frame.minY ?? 0
        app.buttons["Send"].tap()
        sleep(2)  // The demo answers at once; give the chat a moment to lay it out.
        XCTAssertFalse(inView(text("Second hello")), "the new message stays below a reader who scrolled up")
        if let reading {
            XCTAssertTrue(inView(reading), "what they were reading is still in view")
            XCTAssertEqual(reading.frame.minY, readingAt, accuracy: 80, "and roughly where it was")
        }
        shot("05b-scrolled-up")

        // A photo: picked, then refused.
        if pickAPhoto() {
            XCTAssertTrue(text("Photos aren't sent in the demo.").waitForExistence(timeout: 10))
            shot("06-photo")
            app.buttons["Remove image"].firstMatch.tapIfThere()
        }
        app.buttons["Back"].firstMatch.tapIfThere()  // none on an iPad: the chat is the right column

        // A pairing link while the demo runs: asked first, and it says what adding does.
        // Through the system, as from the Camera or Safari: the running app takes it.
        XCUIDevice.shared.system.open(URL(string: "pocketfold://add?host=mybox.tail1234.ts.net")!)
        // The system may ask "Open in "Pocket Fold"?" first, as for any link.
        let open = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Open"]
        if open.waitForExistence(timeout: 3) { open.tap() }
        XCTAssertTrue(text("This ends the demo.").waitForExistence(timeout: 10))
        shot("07-link")
        app.buttons["CANCEL"].firstMatch.tap()

        // Settings ▸ Computers: the demo row and END DEMO, and no + Add computer.
        app.buttons["Settings"].firstMatch.tap()
        let row = text("DEMO · not a real computer")
        for _ in 0..<6 where !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["+ Add computer"].exists)
        shot("08-computers")
        app.buttons["END DEMO"].firstMatch.tap()
        XCTAssertTrue(tryDemo.waitForExistence(timeout: 10), "END DEMO goes back to Welcome")
        shot("09-ended")

        // Quit during a demo and open again: it is gone.
        tryDemo.tap()
        XCTAssertTrue(text("Made-up sessions on two made-up computers. Nothing is sent anywhere.").waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        XCTAssertTrue(tryDemo.waitForExistence(timeout: 10), "a new launch starts at Welcome")
        XCTAssertFalse(text("Made-up sessions on two made-up computers. Nothing is sent anywhere.").exists)
        shot("10-reopened")
    }

    /// Five or six screens for the App Store, from the demo. Run with the simulator in dark mode
    /// and a clean status bar. The iPad gets all three overviews (a launch argument, as if ticked
    /// in Settings).
    func testAppStoreScreens() throws {
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        if pad { app.launchArguments += ["-overviews", "party,tower,timeline"] }
        app.launch()
        let tryDemo = app.buttons["No computer at hand? Try the demo ▸"]
        XCTAssertTrue(tryDemo.waitForExistence(timeout: 10))
        shot("store-6-welcome")
        tryDemo.tap()
        let answerNext = app.buttons.containing(label: "Answer next").firstMatch
        XCTAssertTrue(answerNext.waitForExistence(timeout: 10))
        if pad {
            openSession("Plant care page layout")
            XCTAssertTrue(text("Yes: in landscape there's room for both columns again, so it switches back to the grid. Want me to add a test for that breakpoint?").waitForExistence(timeout: 10))
            shot("store-1-home")
        } else {
            // From the very top: the counter box and the list under it.
            sleep(1)
            shot("store-1-home")
            // Up a little, so more of the list shows (the header still says DEMO).
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
            from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.34)))
            sleep(1)
            shot("store-1b-home-list")
            app.swipeDown()
            sleep(1)
        }

        answerNext.tap()
        let yes = app.buttons.containing(label: "1. Yes").firstMatch
        XCTAssertTrue(yes.waitForExistence(timeout: 10))
        yes.tap()
        shot("store-2-answer")

        if pad {
            // The overviews take the whole screen; each stop of the switch is one screen.
            let view = element("View")
            XCTAssertTrue(view.waitForExistence(timeout: 5))
            // MENU · PARTY · TOWER · TIMELINE: tap each label where it sits on the switch.
            for (n, stop) in [(3, 1), (4, 2), (5, 3)] {
                view.coordinate(withNormalizedOffset: CGVector(dx: (Double(stop) + 0.5) / 4, dy: 0.3)).tap()
                sleep(2)
                shot("store-\(n)-overview")
            }
            // Back to MENU: the app remembers the view, and the next test starts from Home.
            view.coordinate(withNormalizedOffset: CGVector(dx: 0.5 / 4, dy: 0.3)).tap()
        } else {
            app.buttons["Back"].firstMatch.tap()
            openSession("Plant care page layout")
            XCTAssertTrue(text("Yes: in landscape there's room for both columns again, so it switches back to the grid. Want me to add a test for that breakpoint?").waitForExistence(timeout: 10))
            shot("store-3-chat")
            app.buttons["Back"].firstMatch.tap()
            let overview = element("Overview")
            XCTAssertTrue(overview.waitForExistence(timeout: 5))
            overview.tap()
            sleep(2)
            shot("store-4-overview")
            // Back to MENU: the app remembers the view, and the next test starts from Home.
            overview.tap()
        }
    }

    // MARK: - Helpers

    /// Any element with this accessibility label, whatever its type.
    private func element(_ label: String) -> XCUIElement { text(label) }

    private func text(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    /// Polls a condition for up to `timeout` seconds.
    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }

    private func openSession(_ title: String) {
        let row = app.buttons.containing(label: title).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
    }

    /// Opens the photo picker and picks the first photo. False when the picker can't be driven here.
    private func pickAPhoto() -> Bool {
        let add = app.buttons["Add image"].firstMatch
        guard add.waitForExistence(timeout: 5) else { return false }
        add.tap()
        let photos = app.buttons["Photos"].firstMatch
        guard photos.waitForExistence(timeout: 5) else { return false }
        photos.tap()
        let photo = app.images.firstMatch
        guard photo.waitForExistence(timeout: 10) else { return false }
        photo.tap()
        let done = app.buttons["Add"].exists ? app.buttons["Add"] : app.buttons["Done"]
        done.firstMatch.tapIfThere()
        return true
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
            try? screenshot.pngRepresentation.write(to: url)
        }
    }
}

private extension XCUIElementQuery {
    func containing(label: String) -> XCUIElementQuery {
        matching(NSPredicate(format: "label CONTAINS %@", label))
    }
}

private extension XCUIElement {
    func tapIfThere() { if exists && isHittable { tap() } }

    func scrollIntoView(in app: XCUIApplication) {
        for _ in 0..<4 where !isHittable { app.swipeUp() }
    }
}
