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
}
