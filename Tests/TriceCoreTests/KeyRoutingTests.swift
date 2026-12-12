import Foundation
import Testing
@testable import TriceCore

/// The Mac shortcuts and where a key goes: to the text field being edited, to the menus first,
/// or AppKit's usual way.
@Suite struct KeyRoutingTests {
    @Test func removeAnswersTheDeleteKeyNotForwardDelete() {
        // U+007F in a menu item means ⌦; with it, ⌘⌫ did nothing and only fn-⌘-Delete removed.
        #expect(Shortcuts.remove.press == KeyPress(.delete, .command))
        #expect(Shortcuts.remove.press.menuCharacter == "\u{8}")
        #expect(KeyPress(.forwardDelete).menuCharacter == "\u{7F}")
        #expect(Shortcuts.remove.press.symbols == "⌘⌫")
    }

    @Test func noTwoCommandsShareAKey() {
        let presses = Shortcuts.all.map(\.press)
        #expect(Set(presses).count == presses.count)
        #expect(Set(Shortcuts.all.map(\.title)).count == Shortcuts.all.count)
    }

    @Test func theKeysThePlayerAndListsNeed() {
        #expect(Shortcuts.playPause.press == KeyPress(.character(" ")))
        #expect(Shortcuts.play.press == KeyPress(.returnKey))
        #expect(Shortcuts.skipBack.press == KeyPress(.leftArrow) && Shortcuts.skipForward.press == KeyPress(.rightArrow))
        #expect(Shortcuts.volumeUp.press.symbols == "⌘↑" && Shortcuts.volumeDown.press.symbols == "⌘↓")
        #expect(Shortcuts.mute.press.symbols == "⌥⌘↓")
        #expect(Shortcuts.newFolder.press.symbols == "⇧⌘N" && Shortcuts.rename.press.symbols == "⇧⌘R")
        #expect(Shortcuts.info.press.symbols == "⌘I" && Shortcuts.info.menu == "Item")
        #expect(Shortcuts.find.press.symbols == "⌘F" && Shortcuts.importFiles.press.symbols == "⌘O")
        #expect(Shortcuts.download.press.symbols == "⇧⌘D" && Shortcuts.showLibrary.press.symbols == "⌘0")
        // Previous and next item are ⌘← and ⌘→, as in IINA and VLC; plain ← and → skip.
        #expect(Shortcuts.previous.press.symbols == "⌘←" && Shortcuts.next.press.symbols == "⌘→")
        #expect(Shortcuts.repeatMode.press.symbols == "⌘R" && Shortcuts.goToCurrent.press.symbols == "⌘L")
        #expect(Shortcuts.miniPlayer.press.symbols == "⇧⌘M" && Shortcuts.escape.press.symbols == "Esc")
        // ↑ and ↓ move through lists; they are no shortcut.
        #expect(!Shortcuts.all.contains { $0.press == KeyPress(.upArrow) || $0.press == KeyPress(.downArrow) })
    }

    /// ⌥⌘← and ⌥⌘→ skip as ← and → do, also while text is edited; on the video ↑ and ↓ turn the volume
    /// up and down as ⌘↑ and ⌘↓ do, and elsewhere move through lists. A sheet keeps them all.
    @Test func someKeysDoWhatAShortcutDoes() {
        let back = KeyPress(.leftArrow, [.option, .command]), forward = KeyPress(.rightArrow, [.option, .command])
        for editing in [false, true] {
            #expect(KeyRouting.route(back, editingText: editing, inSheet: false) == .menus(as: Shortcuts.skipBack.press))
            #expect(KeyRouting.route(forward, editingText: editing, inSheet: false, onPlayer: true)
                    == .menus(as: Shortcuts.skipForward.press))
            #expect(KeyRouting.route(back, editingText: editing, inSheet: true) == .usual)
        }
        #expect(KeyRouting.route(KeyPress(.upArrow), editingText: false, inSheet: false, onPlayer: true)
                == .menus(as: Shortcuts.volumeUp.press))
        #expect(KeyRouting.route(KeyPress(.downArrow), editingText: false, inSheet: false, onPlayer: true)
                == .menus(as: Shortcuts.volumeDown.press))
        #expect(KeyRouting.route(KeyPress(.upArrow), editingText: false, inSheet: false) == .usual, "a list's")
        #expect(KeyRouting.route(KeyPress(.upArrow), editingText: true, inSheet: false, onPlayer: true) == .textField)
        // None is a shortcut of its own, and each stands for one that is.
        for (press, shortcut) in Shortcuts.aliases.merging(Shortcuts.playerAliases, uniquingKeysWith: { first, _ in first }) {
            #expect(!Shortcuts.all.contains { $0.press == press }, "\(press.symbols)")
            #expect(Shortcuts.all.contains(shortcut))
        }
    }

    @Test func whileTextIsEditedItsKeysStayWithTheField() {
        let typed: [KeyPress] = [
            KeyPress(.character(" ")), KeyPress(.character("m")), KeyPress(.character("F"), .shift),
            KeyPress(.character("e"), .option), KeyPress(.leftArrow), KeyPress(.rightArrow), KeyPress(.upArrow),
            KeyPress(.downArrow), KeyPress(.leftArrow, .shift), KeyPress(.delete), KeyPress(.forwardDelete),
            KeyPress(.returnKey), KeyPress(.escape), KeyPress(.tab),
            KeyPress(.leftArrow, .command), KeyPress(.rightArrow, .command), KeyPress(.upArrow, .command),
            KeyPress(.downArrow, .command), KeyPress(.delete, .command),
        ]
        for press in typed {
            #expect(KeyRouting.route(press, editingText: true, inSheet: false) == .textField, "\(press.symbols)")
        }
        // Commands that are no text editing still reach the menus.
        let commands = [Shortcuts.find, Shortcuts.importFiles, Shortcuts.newFolder, Shortcuts.rename, Shortcuts.mute]
        let others = [KeyPress(.character("f"), [.control, .command]), KeyPress(.character("v"), .command)]
        for press in commands.map(\.press) + others {
            #expect(KeyRouting.route(press, editingText: true, inSheet: false) == .usual, "\(press.symbols)")
        }
    }

    @Test func inASheetReturnAndEscapeStillPressItsButtons() {
        #expect(KeyRouting.route(KeyPress(.returnKey), editingText: true, inSheet: true) == .usual)
        #expect(KeyRouting.route(KeyPress(.escape), editingText: true, inSheet: true) == .usual)
        #expect(KeyRouting.route(KeyPress(.character(" ")), editingText: true, inSheet: true) == .textField)
        #expect(KeyRouting.route(KeyPress(.delete, .command), editingText: true, inSheet: true) == .textField)
        // With no field in use, a sheet keeps every key: Return presses its default button.
        for shortcut in Shortcuts.all {
            #expect(KeyRouting.route(shortcut.press, editingText: false, inSheet: true) == .usual, "\(shortcut.title)")
        }
    }

    /// The grid moves its selection with the arrows, also with ⇧, as Finder's icon view does: ← and →
    /// go to it, not to the menus' skips, which ⌥⌘← and ⌥⌘→ still are. Other keys go as elsewhere.
    @Test func inTheGridTheArrowsMoveTheSelection() {
        for key in [KeyPress.Key.leftArrow, .rightArrow, .upArrow, .downArrow] {
            #expect(KeyRouting.route(KeyPress(key), editingText: false, inSheet: false, inGrid: true) == .focusedView)
            #expect(KeyRouting.route(KeyPress(key, .shift), editingText: false, inSheet: false, inGrid: true) == .focusedView)
            #expect(KeyRouting.route(KeyPress(key), editingText: true, inSheet: false, inGrid: true) == .textField,
                    "the search field keeps its arrows")
            #expect(KeyRouting.route(KeyPress(key), editingText: false, inSheet: true, inGrid: true) == .usual)
        }
        #expect(KeyRouting.route(KeyPress(.leftArrow, [.option, .command]), editingText: false, inSheet: false, inGrid: true)
                == .menus(as: Shortcuts.skipBack.press))
        #expect(KeyRouting.route(KeyPress(.rightArrow, .command), editingText: false, inSheet: false, inGrid: true) == .menusFirst,
                "⌘→ is Next")
        #expect(KeyRouting.route(KeyPress(.returnKey), editingText: false, inSheet: false, inGrid: true) == .menusFirst,
                "Return plays")
        #expect(KeyRouting.route(KeyPress(.rightArrow), editingText: false, inSheet: false) == .menusFirst,
                "in a list → skips")
    }

    /// Playlists, the grid and the queue, as Music and Notes have them: ⌘N makes a playlist, ⌘1 and ⌘2
    /// show the list as rows or as a grid, ⌥⌘U shows what plays next.
    @Test func theKeysOfPlaylistsTheGridAndTheQueue() {
        #expect(Shortcuts.newPlaylist.press.symbols == "⌘N" && Shortcuts.newPlaylist.menu == "File")
        #expect(Shortcuts.asList.press.symbols == "⌘1" && Shortcuts.asGrid.press.symbols == "⌘2")
        #expect(Shortcuts.asList.menu == "View" && Shortcuts.asGrid.menu == "View")
        #expect(Shortcuts.playingNext.press.symbols == "⌥⌘U" && Shortcuts.playingNext.menu == "View")
        for shortcut in [Shortcuts.newPlaylist, Shortcuts.asList, Shortcuts.asGrid, Shortcuts.playingNext] {
            #expect(Shortcuts.all.contains(shortcut))
            #expect(!KeyRouting.isTextEditing(shortcut.press), "\(shortcut.title) leaves text fields alone")
        }
    }

    @Test func outsideTextEveryShortcutGoesToTheMenusFirst() {
        for shortcut in Shortcuts.all {
            #expect(KeyRouting.route(shortcut.press, editingText: false, inSheet: false) == .menusFirst, "\(shortcut.title)")
        }
        // The rest goes the usual way: ↑ and ↓ select in lists, letters jump to a title.
        for press in [KeyPress(.upArrow), KeyPress(.downArrow), KeyPress(.character("m")), KeyPress(.tab),
                      KeyPress(.character("a"), .command), KeyPress(.character("f"), [.control, .command])] {
            #expect(KeyRouting.route(press, editingText: false, inSheet: false) == .usual, "\(press.symbols)")
        }
    }

    /// Controls' skips say the skip interval Settings chose; Settings offers the intervals that have
    /// symbols, and reads any other as the default.
    @Test func theSkipTitlesSayTheInterval() {
        #expect(Shortcuts.skipBack.title == "Skip Back 10 Seconds" && Shortcuts.skipForward.title == "Skip Forward 10 Seconds")
        #expect(Shortcuts.skipBackTitle(seconds: 30) == "Skip Back 30 Seconds")
        #expect(Shortcuts.skipForwardTitle(seconds: 5) == "Skip Forward 5 Seconds")
        #expect(SkipInterval.choices.contains(SkipInterval.defaultSeconds) && SkipInterval.defaultSeconds == 10)
        #expect(SkipInterval.validated(15) == 15 && SkipInterval.validated(7) == 10 && SkipInterval.validated(0) == 10)
    }

    /// In the Settings window a control with the focus (Full Keyboard Access) takes Space, the arrows
    /// and Return, as a Mac app's controls do; ⌘ shortcuts still reach the menus, and so do the skips
    /// that are also typed in text fields.
    @Test func aFocusedControlInSettingsTakesItsKeys() {
        for press in [KeyPress(.character(" ")), KeyPress(.leftArrow), KeyPress(.rightArrow), KeyPress(.downArrow),
                      KeyPress(.returnKey), KeyPress(.rightArrow, .shift)] {
            #expect(KeyRouting.route(press, editingText: false, inSheet: false, onControl: true) == .focusedView,
                    "\(press.symbols)")
        }
        #expect(KeyRouting.route(KeyPress(.character(" ")), editingText: false, inSheet: false) == .menusFirst,
                "elsewhere Space plays or pauses")
        #expect(KeyRouting.route(Shortcuts.next.press, editingText: false, inSheet: false, onControl: true) == .menusFirst)
        #expect(KeyRouting.route(KeyPress(.rightArrow, [.option, .command]), editingText: false, inSheet: false,
                                 onControl: true) == .menus(as: Shortcuts.skipForward.press))
        #expect(KeyRouting.route(KeyPress(.character("w"), .command), editingText: false, inSheet: false,
                                 onControl: true) == .usual)
    }
}
