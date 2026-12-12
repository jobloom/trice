import AppKit
import AVKit
import Testing
import TriceCore
@testable import Trice

/// Space, Return, ← and → are menu shortcuts (Play/Pause, Play, the 10-second skips), and so are ⌘↑,
/// ⌘↓ and ⌘⌫. While a text field is being edited the field gets them, to type a space or move the
/// caret, like everywhere else. Which key goes where is tested in TriceCore's KeyRoutingTests; these
/// tests check the AppKit side: the events, the field editor and the menus.
@MainActor
@Suite(.serialized)
struct TextEditingKeysTests {
    @Test func keyEventsBecomeKeyPresses() {
        #expect(KeyPress(keyDown(.leftArrow, .command)) == KeyPress(.leftArrow, .command))
        #expect(KeyPress(keyDown(.rightArrow, [])) == KeyPress(.rightArrow))
        // The arrows' numeric-pad and function-key flags are no modifiers.
        #expect(KeyPress(keyDown(.upArrow, .command))?.modifiers == .command)
        // The Delete key types U+007F, and is ⌫, not ⌦.
        #expect(KeyPress(keyDown(.delete, .command)) == KeyPress(.delete, .command))
        #expect(KeyPress(keyDown(.carriageReturn, [])) == KeyPress(.returnKey))
        #expect(KeyPress(character(" ", code: 49)) == KeyPress(.character(" ")))
        #expect(KeyPress(character("N", code: 45, [.command, .shift])) == Shortcuts.newFolder.press)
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
        #expect(ShortcutMenu().menu.performKeyEquivalent(with: keyDown(.leftArrow, [])))
        #expect(ShortcutMenu().menu.performKeyEquivalent(with: character(" ", code: 49)))
    }

    @Test func whileAFieldIsEditedItGetsTheKeys() throws {
        let window = FieldWindow()
        defer { window.close() }
        let editor = try window.edit()
        editor.setSelectedRange(NSRange(location: 11, length: 0))

        #expect(TextEditingKeys.handle(keyDown(.leftArrow, .command, in: window.window)))
        #expect(editor.selectedRange() == NSRange(location: 0, length: 0))
        #expect(TextEditingKeys.handle(keyDown(.rightArrow, .command, in: window.window)))
        #expect(editor.selectedRange() == NSRange(location: 11, length: 0))
        #expect(TextEditingKeys.handle(keyDown(.leftArrow, [], in: window.window)))
        #expect(editor.selectedRange() == NSRange(location: 10, length: 0))
        #expect(TextEditingKeys.handle(character(" ", code: 49, in: window.window)))
        #expect(editor.string == "hello worl d")
        #expect(TextEditingKeys.handle(keyDown(.delete, [], in: window.window)))
        #expect(editor.string == "hello world")
        #expect(TextEditingKeys.handle(keyDown(.delete, .command, in: window.window)))
        #expect(editor.string == "d")
    }

    @Test func theAppGivesTheKeysToTheFieldBeforeItsMenus() async throws {
        let window = FieldWindow()
        defer { window.close() }
        let editor = try window.edit()
        editor.setSelectedRange(NSRange(location: 11, length: 0))
        // Enabled items on ←, Space and ⌘⌫ in the menu bar, as Controls and Video have while a
        // video plays.
        let shortcuts = ShortcutMenu()
        let holder = NSMenuItem(title: "Test Controls", action: nil, keyEquivalent: "")
        holder.submenu = shortcuts.menu
        let mainMenu = try #require(NSApp.mainMenu)
        mainMenu.addItem(holder)
        // From whichever menu holds it by then: while the app is active, SwiftUI can rebuild the
        // menu bar when the field's window becomes key, and drop the holder itself.
        defer { holder.menu?.removeItem(holder) }

        // Dispatched like real key presses, through the key monitor the app installs at launch.
        NSApp.sendEvent(keyDown(.leftArrow, [], in: window.window))
        NSApp.sendEvent(character(" ", code: 49, in: window.window))
        #expect(editor.string == "hello worl d")
        NSApp.sendEvent(keyDown(.delete, .command, in: window.window))
        #expect(editor.string == "d")
        // A menu runs its action a moment after claiming a key, once it has flashed its title.
        try await Task.sleep(for: .milliseconds(300))
        #expect(shortcuts.performed.isEmpty)
    }

    @Test func outsideTextTheKeysAreNotKeptForAField() {
        let window = FieldWindow()
        defer { window.close() }
        let player = AVPlayerView()
        window.window.contentView?.addSubview(player)
        window.window.makeFirstResponder(player)
        // ⌃⌥→ is no shortcut, so it goes AppKit's usual way. (→, ⌘→ and ⌥⌘→, which skips like →,
        // are: the menus get them first, and AppKit keeps the key of a disabled item too.)
        #expect(!TextEditingKeys.handle(keyDown(.rightArrow, [.control, .option], in: window.window)))
        #expect(TextEditingKeys.handle(keyDown(.rightArrow, [.command, .option], in: window.window)))
        window.window.makeFirstResponder(nil)
        #expect(!TextEditingKeys.handle(keyDown(.leftArrow, [.control, .option], in: window.window)))
        #expect(TextEditingKeys.handle(keyDown(.leftArrow, [.command, .option], in: window.window)))
    }

    /// With the focus in the library window's grid, the arrows go to it, which moves its selection;
    /// elsewhere, and in other windows, they go to the menus first, where ← and → skip.
    @Test func inTheGridTheArrowsGoToIt() {
        let window = FieldWindow()
        defer { window.close() }
        let grid = KeyRecorder()
        window.window.contentView?.addSubview(grid)
        window.window.identifier = LibraryWindowState.windowIdentifier
        window.window.makeFirstResponder(grid)
        #expect(TextEditingKeys.handle(keyDown(.leftArrow, [], in: window.window), gridFocused: true))
        #expect(TextEditingKeys.handle(keyDown(.rightArrow, .shift, in: window.window), gridFocused: true))
        #expect(grid.keys == [123, 124], "the grid got ← and ⇧→")
        // ⌥⌘→ still skips, through the menus.
        #expect(TextEditingKeys.handle(keyDown(.rightArrow, [.command, .option], in: window.window), gridFocused: true))
        #expect(grid.keys.count == 2)
        // Another window's view is no grid of the library's.
        window.window.identifier = nil
        _ = TextEditingKeys.handle(keyDown(.leftArrow, [], in: window.window), gridFocused: true)
        #expect(grid.keys.count == 2)
    }

    /// A key-down event as the keyboard sends it: arrow keys also carry the numeric-pad and
    /// function-key flags.
    private func keyDown(_ key: NSEvent.SpecialKey, _ modifiers: NSEvent.ModifierFlags,
                         in window: NSWindow? = nil) -> NSEvent {
        let codes: [NSEvent.SpecialKey: UInt16] = [.leftArrow: 123, .rightArrow: 124, .upArrow: 126, .delete: 51,
                                                   .carriageReturn: 36]
        let isArrow = [.leftArrow, .rightArrow, .upArrow].contains(key)
        let characters = String(Character(key.unicodeScalar))
        return NSEvent.keyEvent(with: .keyDown, location: .zero,
                                modifierFlags: isArrow ? modifiers.union([.numericPad, .function]) : modifiers,
                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
                                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                isARepeat: false, keyCode: codes[key] ?? 0)!
    }

    private func character(_ text: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags = [],
                           in window: NSWindow? = nil) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
                         context: nil, characters: text, charactersIgnoringModifiers: text,
                         isARepeat: false, keyCode: code)!
    }
}

/// A view that takes the focus and records the keys it gets, as the grid does.
private final class KeyRecorder: NSView {
    private(set) var keys: [UInt16] = []

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) { keys.append(event.keyCode) }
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

/// A menu with enabled items on ←, Space and ⌘⌫, recording which of them run.
private final class ShortcutMenu: NSObject {
    let menu = NSMenu(title: "Test Controls")
    private(set) var performed: [String] = []

    override init() {
        super.init()
        for shortcut in [Shortcuts.skipBack, Shortcuts.playPause, Shortcuts.remove] {
            let item = NSMenuItem(title: shortcut.title, action: #selector(run(_:)),
                                  keyEquivalent: String(shortcut.press.menuCharacter))
            let mask: NSEvent.ModifierFlags = shortcut.press.modifiers.contains(.command) ? .command : []
            item.keyEquivalentModifierMask = mask
            item.target = self
            menu.addItem(item)
        }
    }

    @objc private func run(_ sender: NSMenuItem) { performed.append(sender.title) }
}
