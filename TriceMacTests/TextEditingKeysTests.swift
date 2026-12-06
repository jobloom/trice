import AppKit
import AVKit
import Testing
@testable import Trice

/// ⌘← and ⌘→ skip 10 seconds and ⌘⌫ removes the selected video, except while a text field is
/// being edited: then the field gets them and moves its caret or deletes, like everywhere else.
@MainActor
@Suite(.serialized)
struct TextEditingKeysTests {
    @Test func onlyCommandArrowsAndCommandDeleteAreShared() {
        #expect(TextEditingKeys.isSharedWithText(keyDown(.leftArrow, .command)))
        #expect(TextEditingKeys.isSharedWithText(keyDown(.rightArrow, .command)))
        #expect(TextEditingKeys.isSharedWithText(keyDown(.delete, .command)))
        #expect(!TextEditingKeys.isSharedWithText(keyDown(.leftArrow, [])))
        #expect(!TextEditingKeys.isSharedWithText(keyDown(.leftArrow, [.command, .shift])))
        #expect(!TextEditingKeys.isSharedWithText(keyDown(.rightArrow, [.command, .option])))
        #expect(!TextEditingKeys.isSharedWithText(keyDown(.upArrow, .command)))
        #expect(!TextEditingKeys.isSharedWithText(keyDown(.delete, [])))
    }

    @Test func onlyEditableTextCountsAsEditing() {
        let editable = NSTextView()
        let selectable = NSTextView()
        selectable.isEditable = false
        #expect(TextEditingKeys.isEditingText(editable))
        #expect(!TextEditingKeys.isEditingText(selectable))
        #expect(!TextEditingKeys.isEditingText(AVPlayerView()))
        #expect(!TextEditingKeys.isEditingText(NSTableView()))
        #expect(!TextEditingKeys.isEditingText(nil))
    }

    /// Why the field needs help: AppKit offers a key to the menus before the focused field, and a
    /// menu that claims it ends its journey there.
    @Test func aMenuItemWouldOtherwiseTakeTheKey() {
        #expect(SkipBackMenu().menu.performKeyEquivalent(with: keyDown(.leftArrow, .command)))
    }

    @Test func whileAFieldIsEditedItGetsTheKeys() throws {
        let window = FieldWindow()
        defer { window.close() }
        let editor = try window.edit()
        editor.setSelectedRange(NSRange(location: 11, length: 0))

        #expect(TextEditingKeys.sendToEditedText(keyDown(.leftArrow, .command, in: window.window)))
        #expect(editor.selectedRange() == NSRange(location: 0, length: 0))
        #expect(TextEditingKeys.sendToEditedText(keyDown(.rightArrow, .command, in: window.window)))
        #expect(editor.selectedRange() == NSRange(location: 11, length: 0))
        #expect(TextEditingKeys.sendToEditedText(keyDown(.delete, .command, in: window.window)))
        #expect(editor.string.isEmpty)
    }

    @Test func theAppGivesTheKeysToTheFieldBeforeItsMenus() async throws {
        let window = FieldWindow()
        defer { window.close() }
        let editor = try window.edit()
        editor.setSelectedRange(NSRange(location: 11, length: 0))
        // An enabled ⌘← item in the menu bar, as Controls > Skip Back is while a video plays.
        let skipBack = SkipBackMenu()
        let holder = NSMenuItem(title: "Test Controls", action: nil, keyEquivalent: "")
        holder.submenu = skipBack.menu
        let mainMenu = try #require(NSApp.mainMenu)
        mainMenu.addItem(holder)
        defer { mainMenu.removeItem(holder) }

        // Dispatched like a real key press, through the key monitor the app installs at launch.
        NSApp.sendEvent(keyDown(.leftArrow, .command, in: window.window))
        #expect(editor.selectedRange() == NSRange(location: 0, length: 0))
        // A menu runs its action a moment after claiming a key, once it has flashed its title.
        try await Task.sleep(for: .milliseconds(300))
        #expect(skipBack.performed == 0)
    }

    @Test func outsideTextTheMenusGetTheKeys() {
        let window = FieldWindow()
        defer { window.close() }
        let player = AVPlayerView()
        window.window.contentView?.addSubview(player)
        window.window.makeFirstResponder(player)
        #expect(!TextEditingKeys.sendToEditedText(keyDown(.rightArrow, .command, in: window.window)))
        window.window.makeFirstResponder(nil)
        #expect(!TextEditingKeys.sendToEditedText(keyDown(.leftArrow, .command, in: window.window)))
    }

    /// A key-down event as the keyboard sends it: arrow keys also carry the numeric-pad and
    /// function-key flags.
    private func keyDown(_ key: NSEvent.SpecialKey, _ modifiers: NSEvent.ModifierFlags,
                         in window: NSWindow? = nil) -> NSEvent {
        let codes: [NSEvent.SpecialKey: UInt16] = [.leftArrow: 123, .rightArrow: 124, .upArrow: 126, .delete: 51]
        let isArrow = [.leftArrow, .rightArrow, .upArrow].contains(key)
        let characters = String(Character(key.unicodeScalar))
        return NSEvent.keyEvent(with: .keyDown, location: .zero,
                                modifierFlags: isArrow ? modifiers.union([.numericPad, .function]) : modifiers,
                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
                                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                isARepeat: false, keyCode: codes[key] ?? 0)!
    }
}

/// A window with a text field that says "hello world".
@MainActor
private final class FieldWindow {
    let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 420, height: 120),
                          styleMask: [.titled], backing: .buffered, defer: false)
    private let field = NSTextField(string: "hello world")

    init() {
        window.isReleasedWhenClosed = false
        field.frame = NSRect(x: 20, y: 48, width: 300, height: 24)
        window.contentView?.addSubview(field)
        window.makeKeyAndOrderFront(nil)
    }

    /// Starts editing the field and returns its field editor.
    func edit() throws -> NSTextView {
        try #require(window.makeFirstResponder(field))
        return try #require(window.firstResponder as? NSTextView)
    }

    func close() { window.close() }
}

/// A menu with an enabled Skip Back 10 Seconds item on ⌘←, counting how often it runs.
private final class SkipBackMenu: NSObject {
    let menu = NSMenu(title: "Test Controls")
    private(set) var performed = 0

    override init() {
        super.init()
        let item = NSMenuItem(title: "Skip Back 10 Seconds", action: #selector(skipBack(_:)),
                              keyEquivalent: String(Character(NSEvent.SpecialKey.leftArrow.unicodeScalar)))
        item.keyEquivalentModifierMask = .command
        item.target = self
        menu.addItem(item)
    }

    @objc private func skipBack(_ sender: Any?) { performed += 1 }
}
