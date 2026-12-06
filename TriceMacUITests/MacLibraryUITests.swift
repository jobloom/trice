import XCTest

final class MacLibraryUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testEmptyLibraryOpensTheImporterFromTheToolbarTheFileMenuAndCommandO() {
        let app = XCUIApplication()
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launch()

        XCTAssertTrue(app.staticTexts["Make room for your favorites"].waitForExistence(timeout: 15))
        let add = app.buttons.matching(identifier: "import-video").firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        XCTAssertTrue(add.isEnabled)
        add.click()
        assertImporterOpensAndCancels(in: app)

        app.menuBars.menuBarItems["File"].click()
        let importItem = app.menuItems["Import Videos…"]
        XCTAssertTrue(importItem.waitForExistence(timeout: 5))
        XCTAssertTrue(importItem.isEnabled)
        importItem.click()
        assertImporterOpensAndCancels(in: app)

        app.typeKey("o", modifierFlags: .command)
        assertImporterOpensAndCancels(in: app)
        XCTAssertTrue(add.isEnabled)
    }

    /// Paste a link, pick a quality, watch the progress and find the video in the sidebar. The app
    /// talks to its stand-in YouTube (debug builds only), never to the real site.
    func testDownloadFromYouTubeIntoTheLibrary() {
        let app = XCUIApplication()
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_YOUTUBE"] = "1"
        app.launch()

        XCTAssertTrue(app.staticTexts["Make room for your favorites"].waitForExistence(timeout: 20))
        let download = app.buttons.matching(identifier: "download-video").firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 60))
        download.click()
        XCTAssertTrue(app.staticTexts["YouTube downloads are for personal use"].waitForExistence(timeout: 10))
        app.buttons["accept-notice"].click()

        let link = app.textFields["youtube-link"]
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        link.click()
        link.typeText("https://youtu.be/UiTestVideo")
        app.buttons["find-video"].click()
        let quality = app.buttons["quality-360p"]
        XCTAssertTrue(quality.waitForExistence(timeout: 90))
        XCTAssertTrue(app.buttons["quality-720p"].exists)
        quality.click()
        app.buttons["start-download"].click()

        let progress = app.descendants(matching: .any)["download-progress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 10), "the download's progress shows")
        // A sidebar row reads as one button: "Sunrise over the bay, 0:00:02 · 13 KB".
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Sunrise over the bay")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 60), "the video is in the library")
        XCTAssertTrue(progress.waitForNonExistence(timeout: 30))
    }

    /// The Open panel shows as a sheet on the window; Escape cancels it.
    private func assertImporterOpensAndCancels(in app: XCUIApplication,
                                               file: StaticString = #filePath, line: UInt = #line) {
        let types = [XCUIElement.ElementType.sheet, .dialog].map { NSNumber(value: $0.rawValue) }
        let panel = app.descendants(matching: .any)
            .matching(NSPredicate(format: "elementType IN %@", types)).firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 15), "the Open panel appears", file: file, line: line)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(panel.waitForNonExistence(timeout: 10), "Escape cancels it", file: file, line: line)
    }
}
