import AppKit

/// Keeps menu shortcuts that are also text-editing keys away from a text field being edited.
///
/// ⌘← and ⌘→ (Controls > Skip Back and Skip Forward) and ⌘⌫ (Video > Remove from Library…) also
/// move to the start or end of a line and delete to the start of it. AppKit offers a key to the
/// menu bar before the focused view sees it, so those menu items would take the keys from the
/// search field or the rename field. The app runs every key press through `sendToEditedText(_:)`
/// first: while text is being edited, these keys go straight to its window, which gives them to
/// the field, and the menus never see them. Anywhere else they reach the menus as usual.
@MainActor
enum TextEditingKeys {
    /// Gives the event to the field being edited and returns true when it is one of these keys
    /// and text is being edited. Otherwise returns false, and the event is dispatched as usual.
    static func sendToEditedText(_ event: NSEvent) -> Bool {
        guard let window = event.window, belongsToText(event, firstResponder: window.firstResponder) else { return false }
        window.sendEvent(event)
        return true
    }

    static func belongsToText(_ event: NSEvent, firstResponder: NSResponder?) -> Bool {
        isSharedWithText(event) && isEditingText(firstResponder)
    }

    /// ⌘←, ⌘→ or ⌘⌫ with no other modifier. Shift or Option make other keys, which no menu uses.
    static func isSharedWithText(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.numericPad, .function, .capsLock])
        guard modifiers == .command else { return false }
        switch event.specialKey {
        case .leftArrow?, .rightArrow?, .delete?, .backspace?: return true
        default: return false
        }
    }

    /// While a text field has focus, its window's field editor, an editable text view, is the
    /// first responder. Text that can only be selected, such as a message, has nothing to edit.
    static func isEditingText(_ responder: NSResponder?) -> Bool {
        (responder as? NSTextView)?.isEditable == true
    }
}
