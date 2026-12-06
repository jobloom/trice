import XCTest

final class LibraryUITests: XCTestCase {
    func testEmptyLibraryCanOpenFilesImporter() {
        let app = XCUIApplication()
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launch()
        let add = app.buttons.matching(identifier: "import-video").firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        XCTAssertTrue(add.isEnabled)
        add.tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 10))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(add.waitForExistence(timeout: 5))
    }

    /// Paste a link, pick a quality, watch the progress and find the video in the library. The app
    /// talks to its stand-in YouTube (debug builds only), never to the real site.
    func testDownloadFromYouTubeIntoTheLibrary() {
        let app = XCUIApplication()
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_YOUTUBE"] = "1"
        app.launch()

        let download = app.buttons.matching(identifier: "download-video").firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 60))
        download.tap()
        XCTAssertTrue(app.staticTexts["YouTube downloads are for personal use"].waitForExistence(timeout: 10))
        app.buttons["accept-notice"].tap()

        let link = app.textFields["youtube-link"]
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        link.tap()
        link.typeText("https://youtu.be/UiTestVideo")
        app.buttons["find-video"].tap()
        let quality = app.buttons["quality-360p"]
        XCTAssertTrue(quality.waitForExistence(timeout: 90))
        XCTAssertTrue(app.buttons["quality-720p"].exists)
        XCTAssertTrue(app.staticTexts["Sunrise over the bay"].exists)
        quality.tap()
        app.buttons["start-download"].tap()

        let progress = app.descendants(matching: .any)["download-progress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 10), "the download's progress shows")
        XCTAssertTrue(app.staticTexts["Sunrise over the bay"].waitForExistence(timeout: 60), "the video is in the library")
        XCTAssertTrue(progress.waitForNonExistence(timeout: 30))
        XCTAssertFalse(app.descendants(matching: .any)["interrupted-download"].exists)
    }
}
