import XCTest

/// The README screenshots of the Mac window, taken by the Screenshots workflow. Each is attached
/// to the test result as "Mac-<screen>" and kept, and the workflow exports them. The
/// TriceMacScreenshots scheme runs these tests; the TriceMac scheme's tests leave them out.
final class MacScreenshotTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testEmptyLibrary() {
        let app = launch(withSampleVideos: false)
        XCTAssertTrue(app.staticTexts["Make room for your favorites"].waitForExistence(timeout: 30))
        snap("empty", of: app)
    }

    func testWindowWithSidebarAndPlayer() {
        let app = launch(withSampleVideos: true)
        // The app makes and imports the sample videos while the library opens.
        XCTAssertTrue(row("Sunrise Ridge", in: app).waitForExistence(timeout: 240))
        settle(3) // for the thumbnails
        snap("library", of: app)

        row("Midnight Hills", in: app).click()
        XCTAssertTrue(app.buttons["Forward 10 Seconds"].waitForExistence(timeout: 30))
        settle(2)
        app.menuBars.menuBarItems["Controls"].click()
        let play = app.menuItems["Play"]
        if play.waitForExistence(timeout: 5), play.isEnabled {
            play.click()
        } else {
            app.typeKey(.escape, modifierFlags: [])
        }
        settle(2)
        // The player shows its controls while the pointer is over the video.
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.5)).hover()
        settle(1)
        snap("player", of: app)
    }

    private func launch(withSampleVideos samples: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        if samples { app.launchEnvironment["TRICE_UI_TEST_SAMPLES"] = "1" }
        // The window opens at its default size, not where an earlier run left it.
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        return app
    }

    /// A video's row: its label, or the label of one of its texts, starts with the title.
    private func row(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    /// Waits without checking anything, so thumbnails and playback can catch up.
    private func settle(_ seconds: TimeInterval) {
        _ = XCTWaiter.wait(for: [XCTestExpectation(description: "settle")], timeout: seconds)
    }

    /// Attaches the window as "Mac-<screen>".
    private func snap(_ screen: String, of app: XCUIApplication) {
        let attachment = XCTAttachment(data: app.windows.firstMatch.screenshot().pngRepresentation,
                                       uniformTypeIdentifier: "public.png")
        attachment.name = "Mac-" + screen
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
