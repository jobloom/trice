import XCTest

/// The README screenshots on iPhone and iPad, taken by the Screenshots workflow. Each is attached
/// to the test result as "<device>-<screen>" and kept, and the workflow exports them. The
/// TriceScreenshots scheme runs these tests; the Trice scheme's tests leave them out.
final class ScreenshotTests: XCTestCase {
    private var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

    override func setUpWithError() throws {
        continueAfterFailure = false
        // In landscape an iPad shows the list next to the video.
        XCUIDevice.shared.orientation = device == "iPad" ? .landscapeLeft : .portrait
    }

    func testEmptyLibrary() {
        let app = launch(withSampleVideos: false)
        XCTAssertTrue(app.staticTexts["Make room for your favorites"].waitForExistence(timeout: 30))
        snap("empty")
    }

    func testLibraryAndPlayer() {
        let app = launch(withSampleVideos: true)
        // The app makes and imports the sample videos while the library opens.
        XCTAssertTrue(row("Sunrise Ridge", in: app).waitForExistence(timeout: 240))
        settle(3) // for the thumbnails
        snap("library")

        // The folders, one step back on iPhone and beside the list on iPad, then one folder.
        let landscapes = app.descendants(matching: .any).matching(identifier: "folder-Landscapes").firstMatch
        if !landscapes.waitForExistence(timeout: 3) { app.navigationBars.buttons.element(boundBy: 0).tap() }
        if landscapes.waitForExistence(timeout: 5) {
            if device == "iPhone" { snap("folders") }
            landscapes.tap()
            settle(2)
            snap("folder")
            let forest = row("Forest Trail", in: app)
            forest.swipeLeft()
            let move = app.buttons["Move"].firstMatch
            if move.waitForExistence(timeout: 5) {
                move.tap()
                settle(1)
                snap("move-sheet")
                app.buttons["Cancel"].firstMatch.tap()
            }
            if device == "iPhone" { app.navigationBars.buttons.element(boundBy: 0).tap() }
            let all = app.descendants(matching: .any).matching(identifier: "all").firstMatch
            if all.waitForExistence(timeout: 5) { all.tap() }
            settle(1)
        }

        row("Midnight Hills", in: app).tap()
        XCTAssertTrue(app.buttons["next-item"].waitForExistence(timeout: 30))
        settle(2) // the saved position is restored
        // A tap on the video, above the buttons in its middle, shows the player's controls, which
        // hide again while it plays.
        let video = app.coordinate(withNormalizedOffset: device == "iPad" ? CGVector(dx: 0.66, dy: 0.25)
                                                                         : CGVector(dx: 0.5, dy: 0.4))
        let play = app.buttons["Play"].firstMatch
        if !play.waitForExistence(timeout: 2) { video.tap() }
        if play.waitForExistence(timeout: 3) { play.tap() }
        settle(3)
        let pause = app.buttons["Pause"].firstMatch
        if !pause.exists { video.tap() }
        _ = pause.waitForExistence(timeout: 2)
        snap(device == "iPad" ? "split-view" : "player")

        guard device == "iPhone" else { return }
        // Back in the list, what plays stays at hand at the bottom.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        settle(2)
        snap("mini-player")
        // A song in the Music folder.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let music = app.descendants(matching: .any).matching(identifier: "folder-Music").firstMatch
        if music.waitForExistence(timeout: 5) {
            music.tap()
            let song = row("Morning Song", in: app)
            if song.waitForExistence(timeout: 10) {
                song.tap()
                settle(3)
                snap("music-player")
            }
        }
    }

    private func launch(withSampleVideos samples: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        if samples { app.launchEnvironment["TRICE_UI_TEST_SAMPLES"] = "1" }
        app.launch()
        return app
    }

    /// A list row, which UI tests find by its title.
    private func row(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "item-" + title).firstMatch
    }

    /// Waits without checking anything, so thumbnails and playback can catch up.
    private func settle(_ seconds: TimeInterval) {
        _ = XCTWaiter.wait(for: [XCTestExpectation(description: "settle")], timeout: seconds)
    }

    /// Attaches the whole screen as "<device>-<screen>".
    private func snap(_ screen: String) {
        let image = XCUIScreen.main.screenshot().image
        // Redrawn, so that a landscape screenshot is stored the right way up.
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        let png = UIGraphicsImageRenderer(size: image.size, format: format).pngData { _ in image.draw(at: .zero) }
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = device + "-" + screen
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
