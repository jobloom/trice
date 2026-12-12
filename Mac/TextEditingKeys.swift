import AppKit
import AVKit
import TriceCore

/// Routes each key press before AppKit dispatches it. `KeyRouting` in TriceCore has the rules.
///
/// AppKit offers a key to the menus before the focused view sees it, so a menu item on Space, an
/// arrow, Return or ⌘⌫ would take the key from the search field, the rename field, the YouTube link
/// or a folder's name. And the video's own player view handles keys such as Space while it has the
/// focus. The app runs every key press through `handle(_:)` first:
/// - while text is being edited, the keys a text field uses go straight to its window, which gives
///   them to the field, and the menus never see them; in a sheet, Return and Escape still press its
///   default and Cancel buttons;
/// - elsewhere in the library window, a key that is a menu shortcut goes to the menus first, so it
///   does the same with the focus in the sidebar, the list or the video;
/// - a few keys do what a shortcut does: ⌥⌘← and ⌥⌘→ skip like ← and →, also while typing, and on
///   the video ↑ and ↓ change the volume like ⌘↑ and ⌘↓ (`Shortcuts.aliases`);
/// - with the focus in the grid, the arrows go to it, which moves its selection as Finder does;
/// - in the Settings window, a control with the focus (Full Keyboard Access) takes Space, the arrows
///   and Return, as controls do in any Mac app.
@MainActor
enum TextEditingKeys {
    /// Returns true when the event was handled here; otherwise it is dispatched as usual.
    /// `gridFocused`: the library window's grid has the focus.
    static func handle(_ event: NSEvent, gridFocused: Bool = false) -> Bool {
        guard let window = event.window, let press = KeyPress(event) else { return false }
        let inSheet = window.sheetParent != nil || window.isSheet || window is NSPanel
        let onPlayer = isOnPlayer(window.firstResponder) || window.styleMask.contains(.fullScreen)
        let inGrid = gridFocused && window.identifier == LibraryWindowState.windowIdentifier && !onPlayer
        let onControl = window === SettingsWindow.current && window.firstResponder is NSControl
        switch KeyRouting.route(press, editingText: isEditingText(window.firstResponder), inSheet: inSheet,
                                onPlayer: onPlayer, inGrid: inGrid, onControl: onControl) {
        case .textField, .focusedView:
            window.sendEvent(event)
            return true
        case .menusFirst:
            return NSApp.mainMenu?.performKeyEquivalent(with: event) == true
        case let .menus(as: shortcut):
            guard let translated = event.pressing(shortcut) else { return false }
            return NSApp.mainMenu?.performKeyEquivalent(with: translated) == true
        case .usual:
            return false
        }
    }

    /// Whether the video has the focus: the player's view, or a view inside it.
    static func isOnPlayer(_ responder: NSResponder?) -> Bool {
        var view = responder as? NSView
        while let current = view {
            if current is AVPlayerView { return true }
            view = current.superview
        }
        return false
    }

    /// While a text field has focus, its window's field editor, an editable text view, is the
    /// first responder. Text that can only be selected, such as a message, has nothing to edit.
    static func isEditingText(_ responder: NSResponder?) -> Bool {
        (responder as? NSTextView)?.isEditable == true
    }
}

extension NSEvent {
    /// This key event as `press` would send it: the same window, time and key code, with the
    /// character and modifiers a menu item on `press` answers. Arrow keys keep their numeric-pad
    /// and function-key flags, as the keyboard sends them.
    func pressing(_ press: KeyPress) -> NSEvent? {
        var flags: NSEvent.ModifierFlags = []
        if press.modifiers.contains(.command) { flags.insert(.command) }
        if press.modifiers.contains(.option) { flags.insert(.option) }
        if press.modifiers.contains(.control) { flags.insert(.control) }
        if press.modifiers.contains(.shift) { flags.insert(.shift) }
        switch press.key {
        case .leftArrow, .rightArrow, .upArrow, .downArrow: flags.formUnion([.numericPad, .function])
        default: break
        }
        let character = String(press.menuCharacter)
        return NSEvent.keyEvent(with: .keyDown, location: locationInWindow, modifierFlags: flags, timestamp: timestamp,
                                windowNumber: windowNumber, context: nil, characters: character,
                                charactersIgnoringModifiers: character, isARepeat: isARepeat, keyCode: keyCode)
    }
}

extension KeyPress {
    /// The key press an `NSEvent` describes, or nil for anything but a key going down. Arrow keys
    /// also carry the numeric-pad and function-key flags, which are no modifiers here.
    init?(_ event: NSEvent) {
        guard event.type == .keyDown else { return nil }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: Modifiers = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        let key: Key
        switch event.specialKey {
        case .leftArrow?: key = .leftArrow
        case .rightArrow?: key = .rightArrow
        case .upArrow?: key = .upArrow
        case .downArrow?: key = .downArrow
        case .carriageReturn?, .enter?, .newline?: key = .returnKey
        case .tab?, .backTab?: key = .tab
        // The Delete key types U+007F; U+0008 comes from Control-H.
        case .delete?, .backspace?: key = .delete
        case .deleteForward?: key = .forwardDelete
        case .some: key = .other
        case nil:
            if event.keyCode == 53 {
                key = .escape
            } else if let character = event.charactersIgnoringModifiers?.lowercased().first {
                key = .character(character)
            } else {
                key = .other
            }
        }
        self.init(key, modifiers)
    }
}
