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

        // A click selects: the preview with Play.
        row("Ocean Hours", in: app).click()
        settle(2)
        snap("selected", of: app)

        // A folder of the samples, then New Folder and Move to.
        element("folder-Landscapes", in: app).click()
        settle(2)
        snap("folder", of: app)
        app.typeKey("n", modifierFlags: [.command, .shift])
        let name = app.textFields["folder-name"]
        if name.waitForExistence(timeout: 5) {
            name.typeText("Music videos")
            settle(1)
            snap("new-folder", of: app)
            app.typeKey(.escape, modifierFlags: [])
        }
        // Two items selected with ⌘-click, and their Move to menu.
        row("Golden Dunes", in: app).click()
        XCUIElement.perform(withKeyModifiers: .command) { row("Sunrise Ridge", in: app).click() }
        row("Sunrise Ridge", in: app).rightClick()
        settle(1)
        // The menu bar has a Move to as well, out of sight; the context menu's is the one on screen.
        let moveTo = app.menuItems.matching(NSPredicate(format: "title == %@", "Move to"))
            .allElementsBoundByIndex.first { $0.isHittable }
        if let moveTo {
            moveTo.hover()
            settle(1)
            snapScreen("move-menu")
        }
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey(.escape, modifierFlags: [])
        element("all", in: app).click()
        settle(1)

        // A double-click plays.
        row("Midnight Hills", in: app).doubleClick()
        XCTAssertTrue(app.buttons["next-item"].waitForExistence(timeout: 30))
        settle(2)
        app.menuBars.menuBarItems["Controls"].click()
        settle(1)
        // Controls' Play, not the selection menu's, which is out of sight; Pause while it plays.
        let play = app.menuItems.matching(NSPredicate(format: "title == %@", "Play"))
            .allElementsBoundByIndex.first { $0.isHittable }
        if let play, play.isEnabled {
            play.click()
        } else {
            app.typeKey(.escape, modifierFlags: [])
        }
        settle(2)
        // The player shows its controls while the pointer is over the video.
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.5)).hover()
        settle(1)
        snap("player", of: app)

        // Full screen: the video alone, with the same controls, then back with Esc.
        // A toolbar button shows up twice, the item and its button: click the first.
        let fullScreen = app.buttons["enter-full-screen"].firstMatch
        if fullScreen.waitForExistence(timeout: 5) {
            fullScreen.click()
            settle(4)
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
            settle(1)
            snapScreen("full-screen")
            app.typeKey(.escape, modifierFlags: [])
            settle(4)
        }

        // At its end, Up Next counts down to the next video of the list. Skip only until it shows,
        // so the picture catches the countdown rather than the next video.
        let upNext = element("up-next", in: app)
        for _ in 0..<20 where !upNext.exists {
            app.typeKey(.rightArrow, modifierFlags: [])
        }
        if upNext.waitForExistence(timeout: 20) {
            settle(0.5)
            snap("up-next", of: app)
            app.typeKey(.escape, modifierFlags: [])
        }

        // A song in the Music folder: its artwork and position, and the mini player.
        element("folder-Music", in: app).click()
        let song = row("Morning Song", in: app)
        if song.waitForExistence(timeout: 10) {
            song.doubleClick()
            settle(3)
            snap("music-player", of: app)
            app.typeKey("m", modifierFlags: [.command, .shift])
            let mini = app.windows["Mini Player"]
            if mini.waitForExistence(timeout: 5) {
                settle(1)
                let attachment = XCTAttachment(data: mini.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
                attachment.name = "Mac-mini-player"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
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

    /// A list row, which UI tests find by its title.
    private func row(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "item-" + title).firstMatch
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Attaches the whole screen, for menus, which are windows of their own, as "Mac-<screen>".
    private func snapScreen(_ screen: String) {
        let attachment = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation,
                                       uniformTypeIdentifier: "public.png")
        attachment.name = "Mac-" + screen
        attachment.lifetime = .keepAlways
        add(attachment)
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
