import AppKit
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
///   does the same with the focus in the sidebar, the list or the video.
@MainActor
enum TextEditingKeys {
    /// Returns true when the event was handled here; otherwise it is dispatched as usual.
    static func handle(_ event: NSEvent) -> Bool {
        guard let window = event.window, let press = KeyPress(event) else { return false }
        let inSheet = window.sheetParent != nil || window.isSheet || window is NSPanel
        switch KeyRouting.route(press, editingText: isEditingText(window.firstResponder), inSheet: inSheet) {
        case .textField:
            window.sendEvent(event)
            return true
        case .menusFirst:
            return NSApp.mainMenu?.performKeyEquivalent(with: event) == true
        case .usual:
            return false
        }
    }

    /// While a text field has focus, its window's field editor, an editable text view, is the
    /// first responder. Text that can only be selected, such as a message, has nothing to edit.
    static func isEditingText(_ responder: NSResponder?) -> Bool {
        (responder as? NSTextView)?.isEditable == true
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
