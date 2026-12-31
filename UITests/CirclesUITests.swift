import XCTest

/// Drives the real app in the Simulator: touches, drags, buttons, sheets and a relaunch.
/// Each test saves screenshots as attachments (kept even when the test passes).
final class CirclesUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    private func launch(_ arguments: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + arguments
        app.launch()
        return app
    }

    private func shot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func percent(_ canvas: XCUIElement) -> Int {
        // A localized percent sign or bidi marker can come before the digits.
        let digits = (canvas.value as? String ?? "").compactMap { $0.wholeNumberValue }
        return Int(digits.map(String.init).joined()) ?? -1
    }

    /// Store gallery: run by itself on a clean, dedicated screenshot simulator at a required native size.
    /// Real app flow only: no demo route, simulated fold, marketing artwork, or generated UI.
    @MainActor
    func testStoreGallery() async throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Store capture runs on a dedicated simulator.")
        #else
        try await captureStoreGallery()
        #endif
    }

    @MainActor
    private func captureStoreGallery() async throws {
        XCUIDevice.shared.orientation = .portrait
        // The UI test bundle shares the app's prepared string tables. Use the
        // test plan language for the gallery, including right-to-left locales.
        let resources = Bundle(for: CirclesUITests.self)
        let language = try XCTUnwrap(resources.preferredLocalizations.first)
        func label(_ key: String) -> String {
            resources.localizedString(forKey: key, value: nil, table: nil)
        }
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", Locale.current.identifier,
                               "-autoAdvance", "NO"]
        app.launch()
        XCTAssertTrue(app.buttons[label("Photos")].firstMatch.waitForExistence(timeout: 15))
        // Play is still present when all saved pictures are finished.
        try XCTSkipIf(app.staticTexts[label("Your pictures")].firstMatch.exists || app.buttons[label("Continue")].firstMatch.exists,
                      "Use a fresh simulator. Leave the existing library intact.")
        XCTAssertFalse(app.progressIndicators[label("Opening pictures")].firstMatch.exists)
        let play = app.buttons[label("Play")].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 15), "Use a clean dedicated simulator with no saved pieces")
        func capture(_ name: String) {
            XCTAssertEqual(app.state, .runningForeground)
            XCTAssertFalse(app.alerts.firstMatch.exists, "An alert obscures \(name)")
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        XCTAssertTrue(play.isHittable)
        capture("store-01-home")
        play.tap()
        // The canvas exists before the artwork finishes loading.
        XCTAssertTrue(app.staticTexts[label("Touch the dot")].firstMatch.waitForExistence(timeout: 15))
        let canvas = app.descendants(matching: .any)[label("Picture canvas")].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 15))
        XCTAssertEqual(percent(canvas), 0)
        canvas.tap()
        let afterTap = percent(canvas)
        XCTAssertGreaterThan(afterTap, 0)
        for row in stride(from: 0.15, through: 0.85, by: 0.14) {
            let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: row))
            let end = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: row + 0.05))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertGreaterThan(percent(canvas), afterTap)
        XCTAssertLessThan(percent(canvas), 100)
        capture("store-02-reveal")
        app.buttons[label("Squircle")].firstMatch.tap()
        app.buttons[label("Glossy")].firstMatch.tap()
        XCTAssertTrue(app.buttons[label("Squircle")].firstMatch.isSelected)
        XCTAssertTrue(app.buttons[label("Glossy")].firstMatch.isSelected)
        capture("store-03-shape-style")
        app.buttons[label("Finish")].firstMatch.tap()
        // The navigation arrow is also labelled "Next picture" even at zero progress.
        let next = app.buttons["finished-next-picture"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 20))
        // ConfettiBurst lasts 1.6 seconds after the finish card appears.
        try await Task.sleep(for: .seconds(2))
        XCTAssertTrue(next.isHittable)
        XCTAssertEqual(percent(canvas), 100)
        capture("store-04-finished")
        app.buttons["finished-share"].firstMatch.tap()
        let export = app.buttons[label("Export")].firstMatch
        XCTAssertTrue(export.waitForExistence(timeout: 15))
        let ready = app.descendants(matching: .any)["share-preview-ready"].firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 30), "A rendered poster must replace the loading indicator")
        capture("store-05-share")
        if !export.isHittable { app.swipeUp() }
        export.tap()
        let another = app.buttons[label("Export another")].firstMatch
        var found = another.waitForExistence(timeout: 240)
        if !found { app.swipeUp(); found = another.waitForExistence(timeout: 10) }
        XCTAssertTrue(found, "Capture the real export result, not a composed mockup")
        let save = app.buttons[label("Save to Files")].firstMatch
        if !save.isHittable { app.swipeUp() }
        XCTAssertTrue(save.isHittable)
        XCTAssertTrue(ready.exists)
        capture("store-06-exported")
    }

    @MainActor
    func testHomeShowsPlayAndSources() {
        let app = launch()
        XCTAssertTrue(app.buttons["Play"].firstMatch.waitForExistence(timeout: 15))
        for name in ["Photos", "Camera", "Emoji", "Link", "Video", "Files", "Paste", "Settings"] {
            XCTAssertTrue(app.buttons[name].firstMatch.exists, "\(name) button missing on home")
        }
        shot("home", app)
        app.buttons["Play"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["Picture canvas"].firstMatch.waitForExistence(timeout: 15))
        shot("play-start", app)
    }

    @MainActor
    func testTouchAndDragRevealThenFinishAndAdvance() {
        let app = launch("-CirclesDemo", "play", "-autoAdvance", "NO")
        let canvas = app.descendants(matching: .any)["Picture canvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 15))
        XCTAssertEqual(percent(canvas), 0)

        canvas.tap()
        let afterTap = percent(canvas)
        XCTAssertGreaterThan(afterTap, 0, "A tap must split the first dot")

        // Sweep a finger over the canvas a few times; each pass goes a level deeper.
        for row in stride(from: 0.15, through: 0.85, by: 0.14) {
            let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: row))
            let end = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: row + 0.05))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        let afterDrag = percent(canvas)
        XCTAssertGreaterThan(afterDrag, afterTap, "Dragging must reveal more")
        shot("play-dragged", app)

        // Change the look while playing.
        app.buttons["Squircle"].firstMatch.tap()
        app.buttons["Glossy"].firstMatch.tap()
        shot("play-squircle-glossy", app)

        app.buttons["Finish"].firstMatch.tap()
        let next = app.buttons["finished-next-picture"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 20), "Finishing must show the finish card")
        shot("play-finished", app)
        next.tap()
        XCTAssertTrue(app.staticTexts["2 of 10"].firstMatch.waitForExistence(timeout: 15), "The journey must move to the second picture")
        // The morph ends on a fresh single dot.
        let fresh = expectation(for: NSPredicate { _, _ in self.percent(canvas) == 0 }, evaluatedWith: nil)
        wait(for: [fresh], timeout: 15)
        shot("play-second-picture", app)

        // Restore the default look for later tests.
        app.buttons["Circle"].firstMatch.tap()
        app.buttons["Flat"].firstMatch.tap()
    }

    @MainActor
    func testShareExportsAVideo() {
        let app = launch("-CirclesDemo", "play", "-autoAdvance", "NO")
        let canvas = app.descendants(matching: .any)["Picture canvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 15))
        canvas.tap()
        app.buttons["Finish"].firstMatch.tap()
        XCTAssertTrue(app.buttons["finished-next-picture"].firstMatch.waitForExistence(timeout: 20))
        app.buttons["finished-share"].firstMatch.tap()
        let export = app.buttons["Export"].firstMatch
        XCTAssertTrue(export.waitForExistence(timeout: 15), "The share sheet must open")
        shot("share-options", app)
        if !export.isHittable { app.swipeUp() }
        export.tap()
        let another = app.buttons["Export another"].firstMatch
        var found = another.waitForExistence(timeout: 240)
        if !found { app.swipeUp(); found = another.waitForExistence(timeout: 10) }
        XCTAssertTrue(found, "The export must finish and offer the result")
        shot("share-exported", app)
    }

    @MainActor
    func testEmojiComposerMakesAPicture() {
        let app = launch("-CirclesDemo", "emoji")
        XCTAssertTrue(app.navigationBars["Emoji"].firstMatch.waitForExistence(timeout: 15))
        let parrot = app.buttons["Parrot"].firstMatch
        if !parrot.waitForExistence(timeout: 5) { app.swipeUp() }
        XCTAssertTrue(parrot.waitForExistence(timeout: 5), "Quick-pick emoji must be listed")
        parrot.tap()
        shot("emoji-composer", app)
        // The home screen under the sheet also has a Play button; take the one that can be touched.
        let play = app.buttons.matching(identifier: "Play").allElementsBoundByIndex.last { $0.isHittable }
        XCTAssertNotNil(play, "The composer must offer Play")
        play?.tap()
        XCTAssertTrue(app.descendants(matching: .any)["Picture canvas"].firstMatch.waitForExistence(timeout: 15))
        shot("emoji-playing", app)
    }

    @MainActor
    func testGuessGameRound() {
        let app = launch("-CirclesDemo", "guess")
        let quick = app.buttons["Quick play"].firstMatch
        XCTAssertTrue(quick.waitForExistence(timeout: 15))
        shot("guess-start", app)
        quick.tap()
        let canvas = app.descendants(matching: .any)["Picture canvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 15))
        canvas.tap()
        canvas.tap()
        XCTAssertTrue(app.buttons["Reveal more"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Reveal more"].firstMatch.tap()
        shot("guess-round", app)
    }

    @MainActor
    func testSettingsPersistAcrossRelaunch() {
        var app = launch("-CirclesDemo", "settings")
        let haptics = app.switches["Haptics"].firstMatch
        XCTAssertTrue(haptics.waitForExistence(timeout: 15))
        let before = haptics.value as? String
        haptics.switches.firstMatch.exists ? haptics.switches.firstMatch.tap() : haptics.tap()
        let changed = haptics.value as? String
        XCTAssertNotEqual(before, changed, "The switch must change")
        shot("settings", app)
        app.terminate()
        app = launch("-CirclesDemo", "settings")
        let again = app.switches["Haptics"].firstMatch
        XCTAssertTrue(again.waitForExistence(timeout: 15))
        XCTAssertEqual(again.value as? String, changed, "A setting must survive a relaunch")
        again.switches.firstMatch.exists ? again.switches.firstMatch.tap() : again.tap() // put it back
    }
}
