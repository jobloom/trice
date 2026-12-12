import Foundation

/// A key press as the Mac app's menus and key routing see it, without AppKit, so their rules are
/// tested here.
public struct KeyPress: Hashable, Sendable {
    public enum Key: Hashable, Sendable {
        /// A key that types a character: a letter (lowercase), a digit, punctuation or Space (" ").
        case character(Character)
        case leftArrow, rightArrow, upArrow, downArrow
        case returnKey, escape, tab
        /// The Delete key, ⌫, which deletes backwards.
        case delete
        /// Forward Delete, ⌦.
        case forwardDelete
        case other
    }

    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let command = Modifiers(rawValue: 1 << 0)
        public static let option = Modifiers(rawValue: 1 << 1)
        public static let control = Modifiers(rawValue: 1 << 2)
        public static let shift = Modifiers(rawValue: 1 << 3)
    }

    public let key: Key
    public let modifiers: Modifiers

    public init(_ key: Key, _ modifiers: Modifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }

    /// The character an AppKit menu item needs to answer this key. For ⌫ that is U+0008: in a
    /// menu, U+007F, the character the key types, stands for Forward Delete, so a menu item on it
    /// answers ⌦ and never ⌫.
    public var menuCharacter: Character {
        switch key {
        case let .character(character): character
        case .leftArrow: "\u{F702}"
        case .rightArrow: "\u{F703}"
        case .upArrow: "\u{F700}"
        case .downArrow: "\u{F701}"
        case .returnKey: "\r"
        case .escape: "\u{1B}"
        case .tab: "\t"
        case .delete: "\u{8}"
        case .forwardDelete: "\u{7F}"
        case .other: "\u{0}"
        }
    }

    /// How the README and help texts write it, such as ⇧⌘N, ⌘⌫ or Space.
    public var symbols: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        switch key {
        case .character(" "): text += "Space"
        case let .character(character): text += String(character).uppercased()
        case .leftArrow: text += "←"
        case .rightArrow: text += "→"
        case .upArrow: text += "↑"
        case .downArrow: text += "↓"
        case .returnKey: text += "Return"
        case .escape: text += "Esc"
        case .tab: text += "Tab"
        case .delete: text += "⌫"
        case .forwardDelete: text += "⌦"
        case .other: text += "?"
        }
        return text
    }
}

/// A Mac menu command with a key. The menus are built from these, and the README lists them.
public struct Shortcut: Hashable, Sendable {
    public let title: String
    public let menu: String
    public let press: KeyPress

    public init(_ title: String, in menu: String, _ key: KeyPress.Key, _ modifiers: KeyPress.Modifiers = []) {
        self.title = title
        self.menu = menu
        press = KeyPress(key, modifiers)
    }
}

public enum Shortcuts {
    /// A new playlist, as in Music.
    public static let newPlaylist = Shortcut("New Playlist", in: "File", .character("n"), .command)
    public static let newFolder = Shortcut("New Folder", in: "File", .character("n"), [.shift, .command])
    public static let importFiles = Shortcut("Import…", in: "File", .character("o"), .command)
    public static let download = Shortcut("Download from YouTube…", in: "File", .character("d"), [.shift, .command])
    public static let find = Shortcut("Find…", in: "Edit", .character("f"), .command)
    /// The list on screen as rows, or as a grid of large pictures, as in Notes.
    public static let asList = Shortcut("as List", in: "View", .character("1"), .command)
    public static let asGrid = Shortcut("as Grid", in: "View", .character("2"), .command)
    /// What plays next: the items added with Play Next and Add to Queue, then the rest of the list,
    /// as Music shows its queue.
    public static let playingNext = Shortcut("Show Playing Next", in: "View", .character("u"), [.option, .command])
    public static let play = Shortcut("Play", in: "Item", .returnKey)
    /// The Info sheet: title, artist or channel, folder, and what Trice knows of the item.
    public static let info = Shortcut("Get Info", in: "Item", .character("i"), .command)
    public static let rename = Shortcut("Rename…", in: "Item", .character("r"), [.shift, .command])
    public static let remove = Shortcut("Remove from Library…", in: "Item", .delete, .command)
    public static let playPause = Shortcut("Play/Pause", in: "Controls", .character(" "))
    public static let stop = Shortcut("Stop", in: "Controls", .character("."), .command)
    public static let previous = Shortcut("Previous", in: "Controls", .leftArrow, .command)
    public static let next = Shortcut("Next", in: "Controls", .rightArrow, .command)
    /// The skips of ← and →, titled with the skip interval Settings chose (`skipBackTitle(seconds:)`);
    /// these titles have the default, 10 seconds.
    public static let skipBack = Shortcut(skipBackTitle(seconds: SkipInterval.defaultSeconds), in: "Controls", .leftArrow)
    public static let skipForward = Shortcut(skipForwardTitle(seconds: SkipInterval.defaultSeconds), in: "Controls",
                                             .rightArrow)
    public static let repeatMode = Shortcut("Repeat", in: "Controls", .character("r"), .command)
    public static let faster = Shortcut("Faster", in: "Controls", .character("]"), .command)
    public static let slower = Shortcut("Slower", in: "Controls", .character("["), .command)
    public static let volumeUp = Shortcut("Volume Up", in: "Controls", .upArrow, .command)
    public static let volumeDown = Shortcut("Volume Down", in: "Controls", .downArrow, .command)
    public static let mute = Shortcut("Mute", in: "Controls", .downArrow, [.option, .command])
    public static let goToCurrent = Shortcut("Go to Current Item", in: "Controls", .character("l"), .command)
    /// Cancels Up Next's countdown, or leaves full screen.
    public static let escape = Shortcut("Exit Full Screen", in: "Controls", .escape)
    public static let showLibrary = Shortcut("Trice", in: "Window", .character("0"), .command)
    public static let miniPlayer = Shortcut("Mini Player", in: "Window", .character("m"), [.shift, .command])

    /// In the order the menus show them.
    public static let all: [Shortcut] = [
        newPlaylist, newFolder, importFiles, download, find, asList, asGrid, playingNext, play, info, rename, remove,
        playPause, stop, previous, next, skipBack, skipForward, repeatMode, faster, slower,
        volumeUp, volumeDown, mute, goToCurrent, escape, showLibrary, miniPlayer,
    ]

    /// "Skip Back 10 Seconds": the Controls menu's title for ←, with the skip interval Settings chose.
    public static func skipBackTitle(seconds: Int) -> String { "Skip Back \(seconds) Seconds" }

    /// "Skip Forward 10 Seconds": the Controls menu's title for →.
    public static func skipForwardTitle(seconds: Int) -> String { "Skip Forward \(seconds) Seconds" }

    /// Keys that do what a menu shortcut does, as in Music: ⌥⌘← and ⌥⌘→ skip like ← and →, and they
    /// work while text is edited too, as no text field uses them.
    public static let aliases: [KeyPress: Shortcut] = [
        KeyPress(.leftArrow, [.option, .command]): skipBack,
        KeyPress(.rightArrow, [.option, .command]): skipForward,
    ]

    /// Keys that do what a menu shortcut does while the video has the focus, where they move
    /// through no list: ↑ and ↓ turn the volume up and down like ⌘↑ and ⌘↓.
    public static let playerAliases: [KeyPress: Shortcut] = [
        KeyPress(.upArrow): volumeUp,
        KeyPress(.downArrow): volumeDown,
    ]
}

/// How far Trice's own skips move the item playing: ← and → and the Controls menu on the Mac, and
/// the buttons of an item without a picture. Settings chooses it; 10 seconds at first. The player's
/// own skip buttons are AVKit's and keep their own (15 seconds on the Mac, 10 on iPhone and iPad).
public enum SkipInterval {
    /// The choices Settings offers, in seconds. Each has a symbol, `gobackward.<seconds>` and
    /// `goforward.<seconds>`.
    public static let choices = [5, 10, 15, 30, 45, 60]
    public static let defaultSeconds = 10

    /// A saved value Settings doesn't offer reads as the default.
    public static func validated(_ seconds: Int) -> Int { choices.contains(seconds) ? seconds : defaultSeconds }
}

/// Where the Mac app sends a key press before AppKit's usual order, in which a key goes to the
/// window's views and then to the menus as a shortcut, and only then to the focused view.
public enum KeyRoute: Equatable, Sendable {
    /// Straight to the text field being edited; the menus never see it.
    case textField
    /// Straight to the view with the focus: the grid, which moves its selection with the arrows, or a
    /// control of the Settings window. The menus never see it.
    case focusedView
    /// To the menus first, so a shortcut does the same wherever the focus is, also on the video.
    case menusFirst
    /// To the menus as another key, one of `Shortcuts.aliases` or `Shortcuts.playerAliases`.
    case menus(as: KeyPress)
    /// AppKit's usual order.
    case usual
}

public enum KeyRouting {
    /// `editingText`: a text field is being edited. `inSheet`: the key window is a sheet, whose
    /// default and Cancel buttons own Return and Escape. `onPlayer`: the video has the focus, or
    /// fills the screen on its own. `inGrid`: the grid has the focus, where the arrows, also with ⇧,
    /// move through the items as in Finder, rather than skip as ← and → do elsewhere (⌥⌘← and ⌥⌘→
    /// still skip). `onControl`: a control of the Settings window has the focus, as it can with Full
    /// Keyboard Access, where Space presses it and the arrows and Return change it, as in any Mac
    /// app, rather than play, pause or skip.
    public static func route(_ press: KeyPress, editingText: Bool, inSheet: Bool, onPlayer: Bool = false,
                             inGrid: Bool = false, onControl: Bool = false) -> KeyRoute {
        if !inSheet, let shortcut = Shortcuts.aliases[press] ?? (onPlayer && !editingText ? Shortcuts.playerAliases[press] : nil) {
            return .menus(as: shortcut.press)
        }
        if onControl, !editingText, press.modifiers.isSubset(of: .shift) {
            switch press.key {
            case .character(" "), .leftArrow, .rightArrow, .upArrow, .downArrow, .returnKey: return .focusedView
            default: break
            }
        }
        if inGrid, !editingText, !inSheet, press.modifiers.isSubset(of: .shift) {
            switch press.key {
            case .leftArrow, .rightArrow, .upArrow, .downArrow: return .focusedView
            default: break
            }
        }
        if editingText {
            if inSheet, press.modifiers.isEmpty, press.key == .returnKey || press.key == .escape { return .usual }
            return isTextEditing(press) ? .textField : .usual
        }
        if !inSheet, Shortcuts.all.contains(where: { $0.press == press }) { return .menusFirst }
        return .usual
    }

    /// The keys a text field uses: anything typed without ⌘ or ⌃, and ⌘ with an arrow or a Delete
    /// key, which move to the start or end of the line or text and delete to the start of the line.
    public static func isTextEditing(_ press: KeyPress) -> Bool {
        if press.modifiers.contains(.control) { return false }
        guard press.modifiers.contains(.command) else { return true }
        guard press.modifiers == .command else { return false }
        switch press.key {
        case .leftArrow, .rightArrow, .upArrow, .downArrow, .delete, .forwardDelete: return true
        default: return false
        }
    }
}
