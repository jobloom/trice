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

    /// iPhone and iPad feel native (#9, P1-10): a tap plays at once, here a two-second clip to the end
    /// of its list, and on an iPhone in landscape the video fills the screen, without the navigation
    /// bar or the transport bar, which come back in portrait. A generated clip stands in for the Files
    /// picker (debug builds only).
    func testATapPlaysAtOnceAndLandscapeFillsTheScreenWithTheVideo() {
        let app = XCUIApplication()
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        XCUIDevice.shared.orientation = isPhone ? .portrait : .landscapeLeft
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_IMPORTS"] = "1"
        app.launch()

        let add = app.buttons.matching(identifier: "import-video").firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 20))
        add.tap()
        let clip = row("Test clip", in: app)
        XCTAssertTrue(clip.waitForExistence(timeout: 60))
        XCTAssertFalse(app.staticTexts["Your own screen"].exists, "no banner takes the list's space")

        clip.tap()
        XCTAssertTrue(app.buttons["next-item"].waitForExistence(timeout: 30), "a tap opens the player")
        XCTAssertTrue(element("end-of-queue", in: app).waitForExistence(timeout: 30),
                      "and plays the clip at once, to the end of its list")
        // A video has the player's own skip buttons only, and nothing explains where the controls are.
        XCTAssertFalse(app.buttons["skip-back"].exists || app.buttons["skip-forward"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "are in the player controls")).firstMatch.exists)
        guard isPhone else { return }
        let actions = app.buttons["Video actions"]
        XCTAssertTrue(actions.waitForExistence(timeout: 10), "in portrait the navigation bar has the item's menu")

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["next-item"].waitForNonExistence(timeout: 10), "the transport bar makes way")
        XCTAssertTrue(actions.waitForNonExistence(timeout: 10), "and so does the navigation bar")
        let player = element("video-player", in: app)
        let fills = poll(timeout: 10) {
            guard player.exists else { return false }
            let video = player.frame, screen = app.windows.firstMatch.frame
            return abs(max(video.width, video.height) - max(screen.width, screen.height)) < 1
                && abs(min(video.width, video.height) - min(screen.width, screen.height)) < 1
        }
        if !fills { keepScreen(of: app, named: "Landscape player") }
        XCTAssertTrue(fills, "the video fills the screen")
        XCTAssertTrue(element("end-of-queue", in: app).exists, "with the end of the list over it")

        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.buttons["next-item"].waitForExistence(timeout: 10), "portrait brings the transport bar back")
        XCTAssertTrue(actions.waitForExistence(timeout: 10), "and the navigation bar")
    }

    /// Share to Trice (#9, P2-13): a YouTube link shared with another app's Share button goes through
    /// Trice's share extension, which opens Trice's download sheet with the link, looked up. Trice's
    /// own share sheet, which lists its share extension too, stands in for Safari's and YouTube's, and
    /// the stand-in YouTube answers (debug builds only).
    func testSharingALinkToTriceOpensTheDownloadSheet() {
        let app = XCUIApplication()
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_YOUTUBE"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_SHARE_LINK"] = "https://youtu.be/UiTestVideo?si=shared"
        app.launch()

        XCTAssertTrue(app.buttons.matching(identifier: "download-video").firstMatch.waitForExistence(timeout: 60),
                      "downloads are ready")
        let share = app.buttons["share-test-link"]
        XCTAssertTrue(share.waitForExistence(timeout: 10))
        share.tap()
        guard let trice = shareSheetApp("Trice", in: app) else { return XCTFail("the share sheet lists Trice") }
        trice.tap()

        // The extension opens Trice by itself, or, where iOS wants the person to ask, shows the link
        // with Open in Trice.
        let notice = app.staticTexts["YouTube downloads are for personal use"]
        let openInTrice = app.buttons["share-open"]
        _ = poll(timeout: 30) { notice.exists || openInTrice.exists }
        if !notice.exists, openInTrice.exists {
            print("== The share extension asked for Open in Trice")
            openInTrice.tap()
        }
        guard notice.waitForExistence(timeout: 30) else {
            keepScreen(of: app, named: "After sharing")
            return XCTFail("Trice's download sheet opens, with the notice the first time")
        }
        app.buttons["accept-notice"].tap()
        let link = app.textFields["youtube-link"]
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        XCTAssertEqual(link.value as? String, "https://www.youtube.com/watch?v=UiTestVideo", "with the link shared")
        XCTAssertTrue(app.buttons["quality-360p"].waitForExistence(timeout: 90), "which is looked up")
        XCTAssertTrue(app.staticTexts["Sunrise over the bay"].exists)
    }

    /// Share to Trice from Safari (#9, P2-13): on a YouTube video's page, Safari's Share button lists
    /// Trice, whose share extension brings Trice forward with the download sheet, the link looked up
    /// by the stand-in YouTube. Safari loads the page from the network.
    func testSharingFromSafariOpensTheDownloadSheet() {
        let app = XCUIApplication()
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_YOUTUBE"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons.matching(identifier: "download-video").firstMatch.waitForExistence(timeout: 60),
                      "downloads are ready")

        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        safari.open(URL(string: "https://www.youtube.com/watch?v=UiTestVideo")!)
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 30), "Safari opens the page")
        // A first launch's welcome.
        for _ in 0..<3 {
            let next = safari.buttons.matching(NSPredicate(format: "label IN %@", ["Continue", "Not Now", "OK"])).firstMatch
            guard next.waitForExistence(timeout: 3) else { break }
            next.tap()
        }
        sleep(5) // the page
        keepScreen(of: safari, named: "Safari")
        guard openSafariShareSheet(safari) else { return XCTFail("Safari's Share button") }
        guard let trice = shareSheetApp("Trice", in: safari) else { return XCTFail("Safari's share sheet lists Trice") }
        trice.tap()

        let notice = app.staticTexts["YouTube downloads are for personal use"]
        let openInTrice = safari.buttons["share-open"]
        _ = poll(timeout: 30) { notice.exists || openInTrice.exists }
        if !notice.exists, openInTrice.exists {
            print("== From Safari, the share extension asked for Open in Trice")
            keepScreen(of: safari, named: "The extension in Safari")
            openInTrice.tap()
        }
        guard notice.waitForExistence(timeout: 30) else {
            keepScreen(of: safari, named: "Safari after sharing")
            keepScreen(of: app, named: "Trice after sharing")
            return XCTFail("Trice comes forward with the download sheet")
        }
        app.buttons["accept-notice"].tap()
        XCTAssertTrue(app.buttons["quality-360p"].waitForExistence(timeout: 90), "the link is looked up")
    }

    /// Opens the share sheet from Safari's Share button: in its toolbar, or, in the compact layout,
    /// under the ⋯ button.
    private func openSafariShareSheet(_ safari: XCUIApplication) -> Bool {
        let share = safari.buttons.matching(NSPredicate(format: "identifier == 'ShareButton' OR label == 'Share'")).firstMatch
        if share.waitForExistence(timeout: 5), share.isHittable {
            share.tap()
            return true
        }
        let more = safari.buttons.matching(NSPredicate(format: "label IN %@ OR identifier CONTAINS[c] 'more'",
                                                       ["More", "More options", "Page Menu", "Page menu"])).firstMatch
        guard more.waitForExistence(timeout: 5) else {
            keepScreen(of: safari, named: "Safari without Share")
            return false
        }
        more.tap()
        let inMenu = safari.descendants(matching: .any).matching(NSPredicate(format: "label == 'Share' OR label == 'Share…'")).firstMatch
        guard inMenu.waitForExistence(timeout: 5) else {
            keepScreen(of: safari, named: "Safari's menu without Share")
            return false
        }
        inMenu.tap()
        return true
    }

    /// The link Trice's share extension opens Trice with (#9, P2-13), on its own: the download sheet
    /// opens with the video, looked up, over the library's own sheet, which closes.
    func testTheShareExtensionsLinkOpensTheDownloadSheet() {
        let app = XCUIApplication()
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_YOUTUBE"] = "1"
        app.launch()

        XCTAssertTrue(app.buttons.matching(identifier: "download-video").firstMatch.waitForExistence(timeout: 60),
                      "downloads are ready")
        showFolders(app)
        app.buttons["settings"].tap()
        XCTAssertTrue(app.buttons["settings-done"].waitForExistence(timeout: 10), "Settings is open")
        app.open(URL(string: "com.jobloom.trice://download?v=UiTestVideo")!)

        guard app.staticTexts["YouTube downloads are for personal use"].waitForExistence(timeout: 30) else {
            keepScreen(of: app, named: "After opening the link")
            return XCTFail("the download sheet opens, with the notice the first time")
        }
        XCTAssertFalse(app.buttons["settings-done"].exists, "in place of Settings")
        app.buttons["accept-notice"].tap()
        let link = app.textFields["youtube-link"]
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        XCTAssertEqual(link.value as? String, "https://www.youtube.com/watch?v=UiTestVideo")
        XCTAssertTrue(app.buttons["quality-360p"].waitForExistence(timeout: 90), "which is looked up")
    }

    /// An app in the share sheet's row of apps, which is scrolled sideways until it shows. Nil when
    /// the sheet doesn't list it, with what the screen holds attached to the test's result.
    private func shareSheetApp(_ name: String, in app: XCUIApplication) -> XCUIElement? {
        let named = NSPredicate(format: "label == %@", name)
        let candidates = [app.collectionViews.cells.matching(named).firstMatch,
                          app.collectionViews.buttons.matching(named).firstMatch]
        var scrolls = 0
        let found = poll(timeout: 30) {
            guard let candidate = candidates.first(where: \.exists) else { return false }
            if candidate.isHittable { return true }
            guard scrolls < 6 else { return false }
            // Drag the row from its last app in view to its first.
            let rowY = candidate.frame.midY
            let row = app.collectionViews.cells.allElementsBoundByIndex
                .filter { $0.exists && abs($0.frame.midY - rowY) < 4 && $0.isHittable }
            if let first = row.min(by: { $0.frame.minX < $1.frame.minX }),
               let last = row.max(by: { $0.frame.minX < $1.frame.minX }), first != last {
                last.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                    .press(forDuration: 0.1, thenDragTo: first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
                scrolls += 1
            }
            return false
        }
        if found { return candidates.first(where: { $0.exists && $0.isHittable }) }
        keepScreen(of: app, named: "Share sheet")
        return nil
    }

    /// What the screen holds, for a failure: attached to the test's result, and in the log, which is
    /// readable without Xcode.
    private func keepScreen(of app: XCUIApplication, named name: String) {
        let tree = app.debugDescription
        print("== \(name):\n\(tree)")
        let screen = XCTAttachment(string: tree)
        screen.name = name
        screen.lifetime = .keepAlways
        add(screen)
    }

    /// Waits until `condition` holds, looking four times a second; whether it did.
    private func poll(timeout: TimeInterval, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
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
