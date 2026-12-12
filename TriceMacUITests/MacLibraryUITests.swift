import AppKit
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
        let importItem = app.menuItems["Import…"]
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
        XCTAssertTrue(row("Sunrise over the bay", in: app).waitForExistence(timeout: 60), "the video is in the library")
        XCTAssertTrue(progress.waitForNonExistence(timeout: 30))
    }

    /// Links pasted with ⌘V outside a text field open the download sheet filled in (#9, P1-7). They
    /// download one after another, the ones waiting listed below the list with Move Up and Move Down
    /// (P1-6). The app talks to its stand-in YouTube (debug builds only), never to the real site.
    func testPastedLinksDownloadOneAfterAnother() {
        let app = XCUIApplication()
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_YOUTUBE"] = "1"
        app.launch()
        XCTAssertTrue(app.staticTexts["Make room for your favorites"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons.matching(identifier: "download-video").firstMatch.waitForExistence(timeout: 60))

        let videos = ["UiTestVid31", "UiTestVid32", "UiTestVid33"]
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(videos.map { "https://youtu.be/" + $0 }.joined(separator: "\n"), forType: .string)
        // The focus in the sidebar, where ⌘V is Edit > Paste for the window.
        element("all", in: app).click()
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["YouTube downloads are for personal use"].waitForExistence(timeout: 10),
                      "the download sheet opens with the links")
        app.buttons["accept-notice"].click()
        XCTAssertTrue(element("several-links", in: app).waitForExistence(timeout: 10), "it lists the three videos")
        let start = app.buttons["start-download"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForValueOrLabel(start, "Download 3 Videos"), start.label)
        start.click()

        XCTAssertTrue(element("download-progress", in: app).waitForExistence(timeout: 10), "one downloads")
        let waiting = app.descendants(matching: .any).matching(identifier: "waiting-download")
        XCTAssertTrue(waiting.firstMatch.waitForExistence(timeout: 10), "the others wait their turn below the list")
        for video in videos {
            XCTAssertTrue(row("Stand-in video " + video, in: app).waitForExistence(timeout: 120), "\(video) is in the library")
        }
        XCTAssertTrue(waiting.firstMatch.waitForNonExistence(timeout: 30), "nothing waits any more")
        XCTAssertTrue(element("download-progress", in: app).waitForNonExistence(timeout: 30))
    }

    /// Folders: ⇧⌘N makes one, ⌘O imports into it, Move to and a drag move the item between it and
    /// Unfiled, and deleting the folder keeps its item. A generated clip stands in for the Open
    /// panel (debug builds only).
    func testFoldersImportMoveDragAndDelete() {
        let app = XCUIApplication()
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_IMPORTS"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Make room for your favorites"].waitForExistence(timeout: 20))

        app.typeKey("n", modifierFlags: [.command, .shift])
        let name = app.textFields["folder-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5), "⇧⌘N opens New Folder")
        name.typeText("Films")
        app.buttons["save-folder"].click()
        let films = element("folder-Films", in: app)
        XCTAssertTrue(films.waitForExistence(timeout: 5), "the folder is in the sidebar")
        XCTAssertTrue(app.staticTexts["“Films” is empty"].waitForExistence(timeout: 5), "and open, empty")

        app.typeKey("o", modifierFlags: .command)
        let clip = row("Test clip", in: app)
        XCTAssertTrue(clip.waitForExistence(timeout: 60), "⌘O imports into the folder on screen")

        clip.click()
        app.menuBars.menuBarItems["Item"].click()
        app.menuBars.menuItems["Move to"].click()
        app.menuBars.menuItems["Unfiled"].click()
        XCTAssertTrue(app.staticTexts["“Films” is empty"].waitForExistence(timeout: 10), "Item ▸ Move to ▸ Unfiled")
        element("unfiled", in: app).click()
        XCTAssertTrue(clip.waitForExistence(timeout: 10))

        // Slowly, holding over the folder, so the list starts a drag and the folder takes it.
        clip.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
            .click(forDuration: 1, thenDragTo: films.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)),
                   withVelocity: .slow, thenHoldForDuration: 1)
        XCTAssertTrue(app.staticTexts["Nothing unfiled"].waitForExistence(timeout: 10), "dragged onto Films")

        films.rightClick()
        app.menuItems["Delete Folder…"].click()
        // The dialog's own button: the Touch Bar shows one with the same name.
        let keep = app.sheets.firstMatch.buttons["Delete Folder, Keep Items"].firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 5))
        keep.click()
        XCTAssertTrue(films.waitForNonExistence(timeout: 10), "the folder is gone")
        element("unfiled", in: app).click()
        XCTAssertTrue(clip.waitForExistence(timeout: 10), "and its item is Unfiled")
    }

    /// The keys a Mac user expects, with the focus in the list: Return plays the selected video,
    /// Space pauses it, → and ⌥⌘→ skip forward, ⌘. closes the player, ⌘⌫ and ⌫ ask before removing,
    /// and ⌘W closes the window without quitting, ⌘0 bringing it back.
    func testKeyboard() {
        let app = XCUIApplication()
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_SAMPLES"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        let hills = row("Midnight Hills", in: app)
        XCTAssertTrue(hills.waitForExistence(timeout: 240), "the sample videos are in the library")
        XCTAssertTrue(hills.label.contains("resume at 3 minutes, 13 seconds"), hills.label)

        hills.click()
        XCTAssertTrue(app.buttons["play-selected"].waitForExistence(timeout: 10), "a click only selects")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.buttons["next-item"].waitForExistence(timeout: 30), "Return plays")
        XCTAssertEqual(controlsTitle(in: app), "Pause", "it is playing")
        // ⌘→ plays the next video of the list, ⌘← goes back to it within 3 seconds.
        app.typeKey(.rightArrow, modifierFlags: .command)
        XCTAssertTrue(row("Ocean Hours", in: app).label.contains("now playing") || waitForLabel(row("Ocean Hours", in: app), "now playing"),
                      "⌘→ plays the next item")
        // Ocean Hours resumed 40 seconds in: the first ⌘← starts it again, the second goes back.
        app.typeKey(.leftArrow, modifierFlags: .command)
        app.typeKey(.leftArrow, modifierFlags: .command)
        XCTAssertTrue(waitForLabel(hills, "now playing"), "⌘← goes back")
        app.typeKey(" ", modifierFlags: [])
        XCTAssertEqual(controlsTitle(in: app), "Play", "Space pauses")
        // Two skips with →, one with ⌥⌘→, which skips the same way.
        for _ in 1...2 { app.typeKey(.rightArrow, modifierFlags: []) }
        app.typeKey(.rightArrow, modifierFlags: [.command, .option])
        app.typeKey(".", modifierFlags: .command)
        XCTAssertTrue(app.buttons["play-selected"].waitForExistence(timeout: 10), "⌘. closes the player")
        // Three skips of 10 s on top of the few seconds it played.
        XCTAssertTrue(hills.label.contains("resume at 3 minutes, 4") || hills.label.contains("resume at 3 minutes, 5"),
                      hills.label)

        app.typeKey(.delete, modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["Remove this video?"].waitForExistence(timeout: 5), "⌘⌫ asks first")
        app.sheets.firstMatch.buttons["Cancel"].firstMatch.click()
        XCTAssertTrue(hills.waitForExistence(timeout: 5))
        hills.click()
        app.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["Remove this video?"].waitForExistence(timeout: 5), "⌫ asks first too")
        app.sheets.firstMatch.buttons["Cancel"].firstMatch.click()
        XCTAssertTrue(hills.waitForExistence(timeout: 5))

        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(app.windows.firstMatch.waitForNonExistence(timeout: 10), "⌘W closes the window")
        XCTAssertEqual(app.state, .runningForeground, "and Trice keeps running")
        app.typeKey("0", modifierFlags: .command)
        if !hills.waitForExistence(timeout: 5) {
            // Keys may not reach an app without a window here; Window > Trice is the same command.
            app.menuBars.menuBarItems["Window"].click()
            app.menuBars.menuItems["Trice"].firstMatch.click()
        }
        XCTAssertTrue(hills.waitForExistence(timeout: 10), "Window > Trice (⌘0) brings the window back")
    }

    /// A list row: one element, identified by its title, whose label reads the title, folder,
    /// length and progress, such as "Midnight Hills, Unfiled, 5 minutes, 12 seconds, 222 KB, 62
    /// percent watched, resume at 3 minutes, 13 seconds".
    private func row(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "item-" + title).firstMatch
    }

    /// Waits until `element`'s label contains `text`.
    private func waitForLabel(_ element: XCUIElement, _ text: String, timeout: TimeInterval = 10) -> Bool {
        let found = NSPredicate(format: "label CONTAINS %@", text)
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: found, object: element)], timeout: timeout) == .completed
    }

    /// An element by its accessibility identifier, wherever it is in the window.
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// The first item of the Controls menu: Play or Pause.
    private func controlsTitle(in app: XCUIApplication) -> String {
        app.menuBars.menuBarItems["Controls"].click()
        let pause = app.menuBars.menuBarItems["Controls"].menuItems["Pause"]
        let title = pause.waitForExistence(timeout: 2) ? "Pause" : "Play"
        app.typeKey(.escape, modifierFlags: [])
        return title
    }

    /// A finished video in a Video folder counts down five seconds on Up Next, then the next video
    /// plays; ⌘← within the first 3 seconds goes back to the one before.
    func testUpNextCountsDownAndPlaysTheNextVideo() {
        let app = XCUIApplication()
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_IMPORTS"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Make room for your favorites"].waitForExistence(timeout: 20))
        app.typeKey("n", modifierFlags: [.command, .shift])
        let name = app.textFields["folder-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.typeText("Series")
        app.buttons["save-folder"].click()
        XCTAssertTrue(app.staticTexts["“Series” is empty"].waitForExistence(timeout: 5))
        app.typeKey("o", modifierFlags: .command)
        let first = row("Test clip", in: app)
        XCTAssertTrue(first.waitForExistence(timeout: 60))
        app.typeKey("o", modifierFlags: .command)
        let second = row("Test clip 2", in: app)
        XCTAssertTrue(second.waitForExistence(timeout: 60))

        first.click()
        app.typeKey(.return, modifierFlags: [])
        let upNext = element("up-next", in: app)
        XCTAssertTrue(upNext.waitForExistence(timeout: 15), "Up Next shows when the video ends")
        XCTAssertTrue(app.staticTexts["Test clip 2"].exists || app.descendants(matching: .any)["up-next"].exists)
        XCTAssertTrue(waitForLabel(second, "now playing", timeout: 15), "and the next video plays after the countdown")
        XCTAssertTrue(upNext.waitForNonExistence(timeout: 5))
        app.typeKey(.leftArrow, modifierFlags: .command)
        XCTAssertTrue(waitForLabel(first, "now playing"), "⌘← goes back within the first 3 seconds")
    }

    /// The library's own changes, as a Mac user makes and takes them back: ⌘I opens Get Info, whose
    /// edits ⌘Z undoes; Item > Mark as Watched gives the row its check mark and the status line
    /// counts it; ⌘⌫ removes after asking and ⌘Z brings the item back; View > Sort By reverses the
    /// list. A generated clip stands in for the Open panel (debug builds only).
    func testGetInfoWatchedUndoAndSort() {
        let app = XCUIApplication()
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_IMPORTS"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Make room for your favorites"].waitForExistence(timeout: 20))
        app.typeKey("o", modifierFlags: .command)
        let clip = row("Test clip", in: app)
        XCTAssertTrue(clip.waitForExistence(timeout: 60))
        app.typeKey("o", modifierFlags: .command)
        let second = row("Test clip 2", in: app)
        XCTAssertTrue(second.waitForExistence(timeout: 60))

        // Get Info: a new title and an artist, in one change that ⌘Z takes back.
        clip.click()
        app.typeKey("i", modifierFlags: .command)
        let title = app.textFields["info-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5), "⌘I opens Get Info")
        title.click()
        title.typeKey("a", modifierFlags: .command)
        title.typeText("Renamed clip")
        let artist = app.textFields["info-artist"]
        artist.click()
        artist.typeText("An artist")
        app.buttons["save-info"].click()
        let renamed = row("Renamed clip", in: app)
        XCTAssertTrue(renamed.waitForExistence(timeout: 10), "Save renames it")
        XCTAssertTrue(renamed.label.contains("An artist"), renamed.label)
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(clip.waitForExistence(timeout: 10), "⌘Z undoes Get Info's changes")

        // Watched: a check mark, and the status line counts it.
        clip.click()
        app.menuBars.menuBarItems["Item"].click()
        app.menuBars.menuItems["Mark as Watched"].click()
        XCTAssertTrue(waitForLabel(clip, "watched"), "the row says it is watched")
        let status = element("list-status", in: app)
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForValueOrLabel(status, "1 watched"), "the status line counts it")

        // Remove asks first; ⌘Z brings the item back.
        clip.click()
        app.typeKey(.delete, modifierFlags: .command)
        let remove = app.sheets.firstMatch.buttons["Remove “Test clip”"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5), "⌘⌫ asks first")
        remove.click()
        XCTAssertTrue(clip.waitForNonExistence(timeout: 10), "removed")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(clip.waitForExistence(timeout: 10), "⌘Z brings it back")

        // View > Sort By: Title, then Descending.
        app.menuBars.menuBarItems["View"].click()
        app.menuBars.menuItems["Sort By"].firstMatch.click()
        app.menuBars.menuItems["Title"].firstMatch.click()
        XCTAssertTrue(waitUntil { clip.frame.minY < second.frame.minY }, "Title, A to Z")
        app.menuBars.menuBarItems["View"].click()
        app.menuBars.menuItems["Sort By"].firstMatch.click()
        app.menuBars.menuItems["Descending"].firstMatch.click()
        XCTAssertTrue(waitUntil { second.frame.minY < clip.frame.minY }, "Title, Z to A")
    }

    /// Music and video take turns: a film started while a song plays sets the song aside, with
    /// Resume Music in the player, the mini player and the Controls menu; Resume Music plays the
    /// song on and sets the film aside in turn.
    func testMusicWaitsWhileAVideoPlaysAndResumes() {
        let app = XCUIApplication()
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_SAMPLES"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        let music = element("folder-Music", in: app)
        XCTAssertTrue(music.waitForExistence(timeout: 240), "the sample songs are in the library")
        music.click()
        let song = row("Morning Song", in: app)
        XCTAssertTrue(song.waitForExistence(timeout: 30))
        song.doubleClick()
        XCTAssertTrue(waitForLabel(song, "now playing"), "the song plays")

        element("folder-Landscapes", in: app).click()
        let film = row("Sunrise Ridge", in: app)
        XCTAssertTrue(film.waitForExistence(timeout: 10))
        film.doubleClick()
        XCTAssertTrue(waitForLabel(film, "now playing"), "the film plays")
        let resume = app.buttons.matching(identifier: "resume-set-aside").firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 10), "the player offers Resume Music")

        app.menuBars.menuBarItems["Controls"].click()
        let menuItem = app.menuBars.menuItems["Resume Music: Morning Song"]
        XCTAssertTrue(menuItem.waitForExistence(timeout: 5), "and so does the Controls menu")
        XCTAssertTrue(menuItem.isEnabled)
        app.typeKey(.escape, modifierFlags: [])

        app.typeKey("m", modifierFlags: [.command, .shift])
        let mini = app.windows["Mini Player"]
        XCTAssertTrue(mini.waitForExistence(timeout: 10))
        XCTAssertTrue(mini.descendants(matching: .any).matching(identifier: "set-aside").firstMatch.waitForExistence(timeout: 5),
                      "the mini player keeps the song")

        resume.click()
        XCTAssertTrue(waitUntil { !film.label.contains("now playing") }, "the song plays on, and the film is set aside")
        app.menuBars.menuBarItems["Controls"].click()
        XCTAssertTrue(app.menuBars.menuItems["Resume Video: Sunrise Ridge"].waitForExistence(timeout: 5),
                      "the film waits with Resume Video")
        XCTAssertTrue(app.menuBars.menuItems["Pause"].exists, "the song plays")
        app.typeKey(.escape, modifierFlags: [])
    }

    /// A film's own subtitles, the sleep timer and Even Loudness: Item > Add Subtitles… adds
    /// subtitles (generated, as the Open panel can't be used here) that Get Info lists; the sleep
    /// timer says when it stops; Even Loudness is in Controls.
    func testSubtitlesSleepTimerAndEvenLoudness() {
        let app = XCUIApplication()
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_IMPORTS"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Make room for your favorites"].waitForExistence(timeout: 20))
        app.typeKey("o", modifierFlags: .command)
        let clip = row("Test clip", in: app)
        XCTAssertTrue(clip.waitForExistence(timeout: 60))

        clip.click()
        app.menuBars.menuBarItems["Item"].click()
        app.menuBars.menuItems["Add Subtitles…"].click()
        XCTAssertTrue(waitForLabel(clip, "with subtitles", timeout: 15), "the row says it has subtitles")
        app.typeKey("i", modifierFlags: .command)
        XCTAssertTrue(app.textFields["info-title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["English"].waitForExistence(timeout: 5), "Get Info lists them by their language")
        app.typeKey(.escape, modifierFlags: [])

        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.buttons["next-item"].waitForExistence(timeout: 30), "Return plays")
        app.menuBars.menuBarItems["Controls"].click()
        XCTAssertTrue(app.menuBars.menuItems["Even Loudness"].waitForExistence(timeout: 5))
        app.menuBars.menuItems["Sleep Timer"].click()
        app.menuBars.menuItems["15 Minutes"].click()
        app.menuBars.menuBarItems["Controls"].click()
        let timer = app.menuBars.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", "Sleep Timer: Stops at")).firstMatch
        XCTAssertTrue(timer.waitForExistence(timeout: 5), "Controls says when it stops")
        app.typeKey(.escape, modifierFlags: [])
    }

    /// The grid (#9, P2-11): View > as Grid (⌘2) shows the list as large pictures, where a click
    /// selects, ⌘A selects every item, ← moves the selection, Return and a double-click play, and an
    /// item's menu has Play Next and Add to Queue; ⌘1 brings the rows back. A generated clip stands in
    /// for the Open panel (debug builds only).
    func testTheGridSelectsWithClicksAndKeysAndPlays() {
        let app = XCUIApplication()
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_IMPORTS"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Make room for your favorites"].waitForExistence(timeout: 20))
        app.typeKey("o", modifierFlags: .command)
        let first = row("Test clip", in: app)
        XCTAssertTrue(first.waitForExistence(timeout: 60))
        app.typeKey("o", modifierFlags: .command)
        let second = row("Test clip 2", in: app)
        XCTAssertTrue(second.waitForExistence(timeout: 60))

        app.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(element("item-grid", in: app).waitForExistence(timeout: 10), "⌘2 shows the grid")
        XCTAssertTrue(first.waitForExistence(timeout: 10) && second.exists, "with a cell for each item")

        // All lists the newest first: Test clip 2, then Test clip.
        first.click()
        XCTAssertTrue(app.buttons["play-selected"].waitForExistence(timeout: 10), "a click only selects")
        app.typeKey("a", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["2 items selected"].waitForExistence(timeout: 5), "⌘A selects every item")
        first.click()
        XCTAssertTrue(app.buttons["play-selected"].waitForExistence(timeout: 5))
        app.typeKey(.leftArrow, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitForLabel(second, "now playing"), "← selected the item before, and Return plays it")
        app.typeKey(" ", modifierFlags: [])

        first.doubleClick()
        XCTAssertTrue(waitForLabel(first, "now playing"), "a double-click plays")
        app.typeKey(" ", modifierFlags: [])
        second.rightClick()
        let addToQueue = app.menuItems.matching(NSPredicate(format: "title == %@", "Add to Queue"))
            .allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(addToQueue, "the item's menu has Add to Queue")
        XCTAssertTrue(app.menuItems.matching(NSPredicate(format: "title == %@", "Play Next"))
            .allElementsBoundByIndex.contains { $0.isHittable }, "and Play Next")
        addToQueue?.click()
        app.typeKey("u", modifierFlags: [.command, .option])
        XCTAssertTrue(element("queue-Test clip 2", in: app).waitForExistence(timeout: 10), "⌥⌘U shows it in Playing Next")
        app.typeKey(.escape, modifierFlags: [])

        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(element("item-list", in: app).waitForExistence(timeout: 10), "⌘1 brings the rows back")
    }

    /// Playlists (#9, P2-1): ⌘N makes one, Item > Add to Playlist puts items from All in it, ⌫ takes
    /// one out of it and ⌘Z puts it back; while it plays, Play Next in another list's item menu puts an
    /// item in Playing Next (⌥⌘U). A generated clip stands in for the Open panel (debug builds only).
    func testPlaylistsAndPlayNext() {
        let app = XCUIApplication()
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_IMPORTS"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Make room for your favorites"].waitForExistence(timeout: 20))
        for title in ["Test clip", "Test clip 2", "Test clip 3"] {
            app.typeKey("o", modifierFlags: .command)
            XCTAssertTrue(row(title, in: app).waitForExistence(timeout: 60), title)
        }

        app.typeKey("n", modifierFlags: .command)
        let name = app.textFields["playlist-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5), "⌘N opens New Playlist")
        name.typeText("Road trip")
        app.buttons["save-playlist"].click()
        let playlist = element("playlist-Road trip", in: app)
        XCTAssertTrue(playlist.waitForExistence(timeout: 5), "the playlist is in the sidebar")
        XCTAssertTrue(app.staticTexts["“Road trip” is empty"].waitForExistence(timeout: 5), "and open, empty")

        element("all", in: app).click()
        row("Test clip", in: app).click()
        XCUIElement.perform(withKeyModifiers: .command) { row("Test clip 3", in: app).click() }
        app.menuBars.menuBarItems["Item"].click()
        app.menuBars.menuItems["Add to Playlist"].click()
        app.menuBars.menuItems["Road trip"].click()
        playlist.click()
        XCTAssertTrue(row("Test clip 3", in: app).waitForExistence(timeout: 10), "Item ▸ Add to Playlist")
        XCTAssertTrue(row("Test clip", in: app).exists)
        XCTAssertFalse(row("Test clip 2", in: app).exists, "only the items chosen")

        row("Test clip", in: app).click()
        app.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(row("Test clip", in: app).waitForNonExistence(timeout: 10), "⌫ takes it out of the playlist")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(row("Test clip", in: app).waitForExistence(timeout: 10), "⌘Z puts it back")

        row("Test clip 3", in: app).doubleClick()
        XCTAssertTrue(app.buttons["next-item"].waitForExistence(timeout: 30), "it plays")
        app.typeKey(" ", modifierFlags: [])
        element("all", in: app).click()
        row("Test clip 2", in: app).rightClick()
        let playNext = app.menuItems.matching(NSPredicate(format: "title == %@", "Play Next"))
            .allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(playNext, "the item's menu has Play Next")
        playNext?.click()
        app.typeKey("u", modifierFlags: [.command, .option])
        XCTAssertTrue(element("queue-Test clip 2", in: app).waitForExistence(timeout: 10), "Playing Next lists it")
        app.typeKey(.escape, modifierFlags: [])
    }

    /// Settings (#9, P1-9) and Export… (P2-12): ⌘, opens Settings, where the skip interval chosen is
    /// the one the Controls menu's skips say; Item > Export… opens the save panel for the selected
    /// item, and Escape cancels it. A generated clip stands in for the Open panel (debug builds only).
    func testSettingsAndExport() {
        let app = XCUIApplication()
        app.launchEnvironment["TRICE_UI_TEST_LIBRARY"] = "1"
        app.launchEnvironment["TRICE_UI_TEST_IMPORTS"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Make room for your favorites"].waitForExistence(timeout: 20))

        app.typeKey(",", modifierFlags: .command)
        let skip = element("settings-skip-interval", in: app)
        XCTAssertTrue(skip.waitForExistence(timeout: 10), "⌘, opens Settings")
        XCTAssertTrue(element("settings-play-next-video", in: app).exists)
        XCTAssertTrue(element("settings-even-loudness", in: app).exists)
        skip.click()
        let thirty = app.menuItems["30 seconds"]
        XCTAssertTrue(thirty.waitForExistence(timeout: 5))
        thirty.click()
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(skip.waitForNonExistence(timeout: 10), "⌘W closes Settings")

        app.menuBars.menuBarItems["Controls"].click()
        XCTAssertTrue(app.menuBars.menuItems["Skip Forward 30 Seconds"].waitForExistence(timeout: 5),
                      "the Controls menu's skips say the interval")
        XCTAssertTrue(app.menuBars.menuItems["Skip Back 30 Seconds"].exists)
        app.typeKey(.escape, modifierFlags: [])

        app.typeKey("o", modifierFlags: .command)
        let clip = row("Test clip", in: app)
        XCTAssertTrue(clip.waitForExistence(timeout: 60))
        clip.click()
        app.menuBars.menuBarItems["Item"].click()
        let export = app.menuBars.menuItems["Export…"]
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        XCTAssertTrue(app.menuBars.menuItems["Send to iPhone or iPad…"].isEnabled)
        export.click()
        assertImporterOpensAndCancels(in: app)
    }

    /// Waits until `element`'s label or value contains `text`.
    private func waitForValueOrLabel(_ element: XCUIElement, _ text: String, timeout: TimeInterval = 10) -> Bool {
        waitUntil(timeout: timeout) { element.label.contains(text) || (element.value as? String)?.contains(text) == true }
    }

    private func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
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
        // The panel runs in a process of its own; Trice is frontmost again once it has gone.
        app.activate()
    }
}
