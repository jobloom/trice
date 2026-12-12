import AppKit
import Testing
import TriceCore
@testable import Trice

/// The app's menu bar, as SwiftUI builds it from `LibraryCommands`.
@MainActor
@Suite(.serialized)
struct MenuBarTests {
    @Test func theMenuBarHasTheStandardMenusPlusVideoAndControls() async throws {
        let titles = try await mainMenu().items.map(\.title)
        for title in ["File", "Edit", "View", "Item", "Controls", "Window", "Help"] {
            #expect(titles.contains(title), "\(title) is in the menu bar: \(titles)")
        }
    }

    /// Every shortcut in the table is on its menu item, with the character AppKit matches to the
    /// key: ⌘⌫ on U+0008, as U+007F would answer ⌦ instead.
    @Test func eachShortcutIsOnItsMenuItem() async throws {
        let menu = try await mainMenu()
        for shortcut in Shortcuts.all {
            let top = try #require(menu.items.first { $0.title == shortcut.menu }?.submenu, "the \(shortcut.menu) menu")
            // Some titles say the state: Play or Pause, the repeat mode, or what Esc does.
            let title = switch shortcut {
            case Shortcuts.playPause: "Play"
            case Shortcuts.repeatMode: "Repeat: Off"
            // The skips say Settings' skip interval.
            case Shortcuts.skipBack: Shortcuts.skipBackTitle(seconds: skipInterval)
            case Shortcuts.skipForward: Shortcuts.skipForwardTitle(seconds: skipInterval)
            default: shortcut.title
            }
            var mask: NSEvent.ModifierFlags = []
            if shortcut.press.modifiers.contains(.command) { mask.insert(.command) }
            if shortcut.press.modifiers.contains(.option) { mask.insert(.option) }
            if shortcut.press.modifiers.contains(.control) { mask.insert(.control) }
            if shortcut.press.modifiers.contains(.shift) { mask.insert(.shift) }
            let found = items(titled: title, in: top)
            #expect(!found.isEmpty, "\(title) is in the \(shortcut.menu) menu")
            #expect(found.contains { $0.keyEquivalent == String(shortcut.press.menuCharacter)
                        && $0.keyEquivalentModifierMask == mask }, "\(title) has \(shortcut.press.symbols)")
        }
        let remove = try #require(item(titled: "Remove from Library…", in: menu))
        #expect(remove.keyEquivalent == "\u{8}")
    }

    /// The library's commands without a key: Mark as Watched and Unwatched, Remove Watched Videos,
    /// Play Next, Add to Queue, Add to Playlist, Send to iPhone or iPad… and Export… in Item, the four
    /// orders and two directions in View > Sort By, and Edit's Undo and Redo, which take the library's
    /// changes back and put them back.
    @Test func theLibrarysOtherCommandsAreInTheirMenus() async throws {
        let menu = try await mainMenu()
        let itemMenu = try #require(menu.items.first { $0.title == "Item" }?.submenu)
        for title in ["Get Info", "Add Subtitles…", "Mark as Watched", "Mark as Unwatched", "Remove Watched Videos…",
                      "Play Next", "Add to Queue", "Add to Playlist", "Send to iPhone or iPad…", "Export…"] {
            #expect(!items(titled: title, in: itemMenu).isEmpty, "Item > \(title)")
        }
        #expect(items(titled: "Add to Playlist", in: itemMenu).first?.submenu.map { !items(titled: "New Playlist…", in: $0).isEmpty }
                == true, "Item > Add to Playlist > New Playlist…")
        // Controls: Even Loudness, the sleep timer and its times, Stop After Current Item and Resume Music.
        let controls = try #require(menu.items.first { $0.title == "Controls" }?.submenu)
        for title in ["Even Loudness", "Stop After Current Item", "Resume Music"] {
            #expect(!items(titled: title, in: controls).isEmpty, "Controls > \(title)")
        }
        let sleep = try #require(items(titled: "Sleep Timer", in: controls).first?.submenu, "Controls > Sleep Timer")
        for title in ["Off", "15 Minutes", "1 Hour", "1 Hour 30 Minutes", "Stop After Current Item"] {
            #expect(!items(titled: title, in: sleep).isEmpty, "Sleep Timer > \(title)")
        }
        let view = try #require(menu.items.first { $0.title == "View" }?.submenu)
        let sortBy = try #require(items(titled: "Sort By", in: view).first?.submenu, "View > Sort By")
        for title in ["Title", "Date Added", "Length", "Last Played", "Ascending", "Descending"] {
            #expect(!items(titled: title, in: sortBy).isEmpty, "Sort By > \(title)")
        }
        let edit = try #require(menu.items.first { $0.title == "Edit" }?.submenu)
        let undo = try #require(edit.items.first { $0.title.hasPrefix("Undo") }, "Edit > Undo")
        #expect(undo.keyEquivalent == "z" && undo.keyEquivalentModifierMask == .command)
        #expect(edit.items.contains { $0.title.hasPrefix("Redo") && $0.keyEquivalent.lowercased() == "z" })
    }

    /// Trice > Settings… (⌘,), as every Mac app has it (#9, P1-9).
    @Test func settingsAreInTheAppMenuWithCommandComma() async throws {
        let menu = try await mainMenu()
        let app = try #require(menu.items.first?.submenu, "the app menu")
        let settings = try #require(app.items.first { $0.title == "Settings…" }, "\(app.items.map(\.title))")
        #expect(settings.keyEquivalent == "," && settings.keyEquivalentModifierMask == .command)
    }

    /// The skip interval the app's model has: Settings' choice, kept in the app's preferences.
    private var skipInterval: Int {
        SkipInterval.validated(UserDefaults.standard.object(forKey: LibraryModel.skipIntervalKey) as? Int
                               ?? SkipInterval.defaultSeconds)
    }

    /// The menu bar once SwiftUI has added the app's own menus to it.
    private func mainMenu() async throws -> NSMenu {
        let deadline = Date().addingTimeInterval(10)
        while NSApp.mainMenu?.items.contains(where: { $0.title == "Controls" }) != true {
            try #require(Date() < deadline, "SwiftUI built the menu bar")
            try await Task.sleep(for: .milliseconds(50))
        }
        return try #require(NSApp.mainMenu)
    }

    /// Every item titled `title`, in `menu` and its submenus.
    private func items(titled title: String, in menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item in
            (item.title == title ? [item] : []) + (item.submenu.map { items(titled: title, in: $0) } ?? [])
        }
    }

    private func item(titled title: String, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            if item.title == title { return item }
            if let submenu = item.submenu, let found = self.item(titled: title, in: submenu) { return found }
        }
        return nil
    }
}
