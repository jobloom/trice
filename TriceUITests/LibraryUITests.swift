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
        // The Files picker is a process of its own, slow to appear on a busy simulator: about 7 s
        // in passing runs, so 10 s was too close.
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 30))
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
        XCTAssertTrue(row("Sunrise over the bay", in: app).waitForExistence(timeout: 60), "the video is in the library")
        XCTAssertTrue(progress.waitForNonExistence(timeout: 30))
        XCTAssertFalse(app.descendants(matching: .any)["interrupted-download"].exists)
    }

    /// Folders: make one, import into it, move the item to Unfiled and back with the move sheet,
    /// and delete the folder keeping its item. A generated clip stands in for the Files picker
    /// (debug builds only).
    func testFoldersImportMoveAndDelete() {
        let app = XCUIApplication()
        // In landscape an iPad shows the folders beside the list.
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_IMPORTS"] = "1"
        app.launch()

        showFolders(app)
        app.buttons["new-folder"].tap()
        let name = app.textFields["folder-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("Films")
        app.buttons["save-folder"].tap()
        XCTAssertTrue(app.staticTexts["“Films” is empty"].waitForExistence(timeout: 10), "the new folder opens, empty")

        app.buttons.matching(identifier: "import-video").firstMatch.tap()
        let clip = row("Test clip", in: app)
        XCTAssertTrue(clip.waitForExistence(timeout: 60), "the import goes into the folder on screen")

        clip.swipeLeft()
        app.buttons["Move"].firstMatch.tap()
        let unfiled = app.buttons["Unfiled"]
        XCTAssertTrue(unfiled.waitForExistence(timeout: 10))
        unfiled.tap()
        XCTAssertTrue(app.staticTexts["“Films” is empty"].waitForExistence(timeout: 10), "moved to Unfiled")

        showFolders(app)
        element("unfiled", in: app).tap()
        XCTAssertTrue(clip.waitForExistence(timeout: 10))
        clip.swipeLeft()
        app.buttons["Move"].firstMatch.tap()
        let films = app.buttons["move-to-Films"]
        XCTAssertTrue(films.waitForExistence(timeout: 10))
        films.tap()
        XCTAssertTrue(app.staticTexts["Nothing unfiled"].waitForExistence(timeout: 10), "and back into Films")

        showFolders(app)
        let folder = element("folder-Films", in: app)
        folder.press(forDuration: 1.2)
        app.buttons["Delete folder"].firstMatch.tap()
        let keep = app.buttons["Delete folder, keep items"]
        XCTAssertTrue(keep.waitForExistence(timeout: 10))
        keep.tap()
        XCTAssertTrue(folder.waitForNonExistence(timeout: 10), "the folder is gone")
        element("unfiled", in: app).tap()
        XCTAssertTrue(clip.waitForExistence(timeout: 10), "and its item is Unfiled")
    }

    /// A removal shows a banner with Undo, which brings the item back; a swipe from the leading
    /// edge marks a video as watched. A generated clip stands in for the Files picker (debug builds
    /// only).
    func testRemoveIsUndoneFromTheBannerAndASwipeMarksWatched() {
        let app = XCUIApplication()
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_IMPORTS"] = "1"
        app.launch()

        let add = app.buttons.matching(identifier: "import-video").firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 20))
        add.tap()
        let clip = row("Test clip", in: app)
        XCTAssertTrue(clip.waitForExistence(timeout: 60))

        clip.swipeLeft()
        app.buttons["Remove"].firstMatch.tap()
        let confirm = app.buttons["Remove from library"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "Remove asks first")
        confirm.tap()
        XCTAssertTrue(clip.waitForNonExistence(timeout: 10), "removed")
        let undo = app.buttons["undo-change"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5), "the banner offers Undo")
        undo.tap()
        XCTAssertTrue(clip.waitForExistence(timeout: 10), "Undo brings it back")

        clip.swipeRight()
        let watched = app.buttons["Watched"].firstMatch
        XCTAssertTrue(watched.waitForExistence(timeout: 10))
        watched.tap()
        let found = NSPredicate(format: "label CONTAINS %@", "watched")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: found, object: clip)], timeout: 10),
                       .completed, "the row says it is watched")
    }

    /// A film's own subtitles: Add Subtitles… in an item's menu adds them (generated, as the Files
    /// picker can't be used here), its row says so, and Info lists them by their language.
    func testAddSubtitlesFromTheItemsMenu() {
        let app = XCUIApplication()
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_IMPORTS"] = "1"
        app.launch()

        let add = app.buttons.matching(identifier: "import-video").firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 20))
        add.tap()
        let clip = row("Test clip", in: app)
        XCTAssertTrue(clip.waitForExistence(timeout: 60))

        clip.press(forDuration: 1.2)
        let addSubtitles = app.buttons["Add Subtitles…"].firstMatch
        XCTAssertTrue(addSubtitles.waitForExistence(timeout: 10), "the item's menu offers Add Subtitles…")
        addSubtitles.tap()
        let found = NSPredicate(format: "label CONTAINS %@", "with subtitles")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: found, object: clip)], timeout: 15),
                       .completed, "the row says it has subtitles")

        clip.press(forDuration: 1.2)
        let info = app.buttons["Info"].firstMatch
        XCTAssertTrue(info.waitForExistence(timeout: 10))
        info.tap()
        XCTAssertTrue(app.staticTexts["English"].waitForExistence(timeout: 10), "Info lists them by their language")
    }

    /// Playlists and the grid (#9, P2-1 and P2-11): Add to Playlist… in an item's menu makes a new
    /// playlist with it, which the sidebar lists and which holds the item; the toolbar's grid button
    /// shows the list as large pictures, where a tap plays. A generated clip stands in for the Files
    /// picker (debug builds only).
    func testPlaylistsAndTheGrid() {
        let app = XCUIApplication()
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_IMPORTS"] = "1"
        app.launch()

        let add = app.buttons.matching(identifier: "import-video").firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 20))
        add.tap()
        let clip = row("Test clip", in: app)
        XCTAssertTrue(clip.waitForExistence(timeout: 60))

        clip.press(forDuration: 1.2)
        let addToPlaylist = app.buttons["Add to Playlist…"].firstMatch
        XCTAssertTrue(addToPlaylist.waitForExistence(timeout: 10), "the item's menu offers Add to Playlist…")
        addToPlaylist.tap()
        let newPlaylist = app.buttons["add-to-new-playlist"]
        XCTAssertTrue(newPlaylist.waitForExistence(timeout: 10))
        newPlaylist.tap()
        let name = app.textFields["playlist-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10), "New Playlist… asks for a name")
        name.tap()
        name.typeText("Road trip")
        app.buttons["save-playlist"].tap()

        showFolders(app)
        let playlist = element("playlist-Road trip", in: app)
        XCTAssertTrue(playlist.waitForExistence(timeout: 10), "the playlist is in the sidebar")
        playlist.tap()
        XCTAssertTrue(clip.waitForExistence(timeout: 10), "and holds the item")

        let toggle = app.buttons.matching(identifier: "layout-toggle").firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.tap()
        XCTAssertTrue(element("item-grid", in: app).waitForExistence(timeout: 10), "the grid shows the list as pictures")
        XCTAssertTrue(clip.waitForExistence(timeout: 10))
        clip.tap()
        XCTAssertTrue(app.buttons["next-item"].waitForExistence(timeout: 30), "a tap plays")
    }

    /// Settings (#9, P1-9) and sending (P2-12): the gear above the folders opens Settings, whose
    /// choices are kept, and an item's menu offers Send to Another Device…. A generated clip stands in
    /// for the Files picker (debug builds only).
    func testSettingsAndSendToAnotherDevice() {
        let app = XCUIApplication()
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_IMPORTS"] = "1"
        app.launch()

        let add = app.buttons.matching(identifier: "import-video").firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 20))
        add.tap()
        let clip = row("Test clip", in: app)
        XCTAssertTrue(clip.waitForExistence(timeout: 60))

        showFolders(app)
        app.buttons["settings"].tap()
        let playsNext = app.switches["settings-play-next-video"]
        XCTAssertTrue(playsNext.waitForExistence(timeout: 10), "the gear opens Settings")
        XCTAssertEqual(playsNext.value as? String, "1", "on at first")
        XCTAssertTrue(app.switches["settings-even-loudness"].exists)
        XCTAssertTrue(element("settings-skip-interval", in: app).exists)
        let music = element("settings-music-download", in: app)
        if !music.waitForExistence(timeout: 3) { app.swipeUp() }
        XCTAssertTrue(music.waitForExistence(timeout: 5), "and the downloads' choices")
        if !playsNext.isHittable { app.swipeDown() }
        // The switch itself, at the row's trailing end.
        playsNext.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(playsNext.value as? String, "0")
        app.buttons["settings-done"].tap()
        XCTAssertTrue(playsNext.waitForNonExistence(timeout: 10))

        app.buttons["settings"].tap()
        XCTAssertTrue(playsNext.waitForExistence(timeout: 10))
        XCTAssertEqual(playsNext.value as? String, "0", "the choice is kept")
        app.buttons["settings-done"].tap()

        element("all", in: app).tap()
        XCTAssertTrue(clip.waitForExistence(timeout: 10))
        clip.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Send to Another Device…"].firstMatch.waitForExistence(timeout: 10),
                      "the item's menu offers Send to Another Device…")
    }

    /// The folders: one step back on iPhone, beside the list on iPad.
    private func showFolders(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let newFolder = app.buttons["new-folder"]
        if newFolder.waitForExistence(timeout: 5) { return }
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(newFolder.waitForExistence(timeout: 10), "the folders show", file: file, line: line)
    }

    /// A list row: one element, identified by its title, whose label reads the title, length and
    /// progress, such as "Midnight Hills, Unfiled, 5 minutes, 12 seconds, 222 KB, 62 percent
    /// watched, resume at 3 minutes, 13 seconds".
    private func row(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "item-" + title).firstMatch
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
