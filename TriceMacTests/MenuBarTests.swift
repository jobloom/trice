import AppKit
import Testing
@testable import Trice

/// The app's menu bar, as SwiftUI builds it from `LibraryCommands`.
@MainActor
@Suite(.serialized)
struct MenuBarTests {
    @Test func theMenuBarHasTheStandardMenusPlusVideoAndControls() async throws {
        let titles = try await mainMenu().items.map(\.title)
        for title in ["File", "Edit", "View", "Video", "Controls", "Window", "Help"] {
            #expect(titles.contains(title), "\(title) is in the menu bar: \(titles)")
        }
    }

    @Test func shortcutsUseTheCharactersTheirKeysSend() async throws {
        let menu = try await mainMenu()
        let expected: [(String, String)] = [
            ("Import Videos…", "o"),
            ("Skip Back 10 Seconds", String(Character(NSEvent.SpecialKey.leftArrow.unicodeScalar))),
            ("Skip Forward 10 Seconds", String(Character(NSEvent.SpecialKey.rightArrow.unicodeScalar))),
            // The Delete key sends U+007F; a menu item on U+0008 shows ⌫ but never matches it.
            ("Remove from Library…", "\u{7F}"),
        ]
        for (title, key) in expected {
            let found = try #require(self.item(titled: title, in: menu), "\(title) is in a menu")
            #expect(found.keyEquivalent == key, "\(title)")
            #expect(found.keyEquivalentModifierMask == .command, "\(title)")
        }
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

    private func item(titled title: String, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            if item.title == title { return item }
            if let submenu = item.submenu, let found = self.item(titled: title, in: submenu) { return found }
        }
        return nil
    }
}
