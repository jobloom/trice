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
