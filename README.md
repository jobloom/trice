# Trice

A local video and music library and player for iPhone, iPad and Mac.

The first milestone is importing files, organizing a private on-device library and resuming
playback with native controls. Development is tracked in [issue #1](https://github.com/jobloom/trice/issues/1);
the plan for daily use is [issue #9](https://github.com/jobloom/trice/issues/9).

## Screenshots

| iPhone: your library | iPhone: watching | iPhone: before the first import |
| --- | --- | --- |
| [![The library on iPhone: five videos with thumbnails, two of them with a progress bar and the time to resume at](docs/screenshots/iphone-library.png)](docs/screenshots/iphone-library.png) | [![A video playing on iPhone in the native player, with 10-second skip buttons below it](docs/screenshots/iphone-player.png)](docs/screenshots/iphone-player.png) | [![The empty library on iPhone, with its Import video and Download from YouTube buttons](docs/screenshots/iphone-empty.png)](docs/screenshots/iphone-empty.png) |

| iPad: the list next to the video | Mac: the sidebar and the player in one window |
| --- | --- |
| [![An iPad in landscape: the library in the sidebar and the selected video playing beside it](docs/screenshots/ipad-split-view.png)](docs/screenshots/ipad-split-view.png) | [![The Mac window: the library in the sidebar and the selected video playing, with the player's controls](docs/screenshots/mac-window.png)](docs/screenshots/mac-window.png) |

The [Screenshots workflow](.github/workflows/screenshots.yml) takes these in the app itself, on
iPhone and iPad simulators and on macOS, with sample videos the app generates for it.

## Platforms

| | Requires | Xcode scheme |
| --- | --- | --- |
| iPhone and iPad | iOS and iPadOS 17 or later | **Trice** |
| Mac (Apple silicon and Intel) | macOS 14 or later | **TriceMac** |

The Mac app is its own SwiftUI app, not the iPad app running on a Mac. Both use the library core in
`Sources/TriceCore`. `App/` holds the iPhone and iPad app, including the library model, playback
session and list rows that the Mac app builds too; `Share/` holds the iPhone and iPad app's share
extension; `Mac/` holds the Mac window, menus and player.

## Install on a Mac

Build it from source with the Command Line Tools; Xcode isn't needed. Install them once with
`xcode-select --install`, then:

```sh
git clone https://github.com/jobloom/trice.git && cd trice && make install
```

`make install` builds an optimized Trice.app for this Mac, quits Trice if it is open, as ⌘Q does, so
it saves the position of what is playing, puts the new app in `~/Applications` in place of the old
one and opens it. To update, run `git pull` and `make install` again.

Your library stays where it is: it lives in Trice's container, not in the app. macOS gives that
container to every build signed to run locally (ad hoc) with Trice's bundle ID, as both
`make install` and CI sign it, so each new build opens the same library without asking.

CI also keeps the universal Release app that each check run on `main` builds and verifies, for 90
days. To install that one instead, quit Trice first:

```sh
cd "$(mktemp -d)" && gh run download -R jobloom/trice -n Trice-mac "$(gh run list -R jobloom/trice -w Check -b main -s success -L 1 --json databaseId -q '.[0].databaseId')" && ditto -x -k Trice-mac.zip ~/Applications && open ~/Applications/Trice.app
```

## Build and test

No server, account or API key is needed; only YouTube downloads use the network. The version of
both apps is set in `Config/Version.xcconfig`; the icons in `App/Assets.xcassets` are placeholders.

**The Mac app without Xcode.** With only the Command Line Tools, `make` builds, tests and installs
the Mac app from `MacPackage/`, a Swift package that compiles the same files as Xcode's TriceMac
target (`App/` and `Mac/`, through links) with `TriceCore`:

| Command | What it does |
| --- | --- |
| `make app` | `build/Trice.app`: optimized, for this Mac, with Trice's bundle ID, App Sandbox and hardened runtime, signed ad hoc |
| `make install` | `make app`, then quits Trice and puts the app in `~/Applications` in place of the old one |
| `make test` | TriceCore's tests, then the Mac app's unit tests inside a sandboxed test host |
| `make check` | MacPackage builds the files Xcode builds, the Mac app's files use no SwiftUI macro the Command Line Tools lack, and the SDK is CI's |

- The app is built with the newest macOS 26 SDK installed, the generation CI's Xcode 26.3 uses, so it
  behaves as CI checked it. The build checks that the app records that SDK.
- `make test` runs the TriceMac scheme's unit tests as Xcode does, inside the app, but in a test
  host of its own, `com.jobloom.trice.tests`, so they never touch your library's container. They
  open windows and need a logged-in session. `TRICE_TEST_FILTER='MenuBarTests' make test` runs only
  the Mac tests that a regular expression matches. The UI tests and the iPhone and iPad tests need
  Xcode; CI runs them.
- The Command Line Tools have no SwiftUI macro plugin, and in the macOS 27 SDK `@State` is a macro:
  the files the Mac app compiles write `@ViewState` instead (`App/LibraryParts.swift`). They have no
  XCTest either, so the tests use Swift Testing.
- The scripts are in `Scripts/`. Nothing is fetched.

**Xcode.** Open `Trice.xcodeproj` in Xcode 26 or later.

- **iPhone and iPad:** choose the Trice scheme and a simulator, then run. For a physical device,
  choose your development team in Signing & Capabilities, for the Trice target and for TriceShare,
  its share extension. A free Apple ID's personal team will do: neither uses an App Group or any
  other capability that needs a paid membership, though its builds stop opening after seven days
  until Xcode installs them again.
- **Mac:** choose the TriceMac scheme and My Mac, then run. It signs to run locally, so no team is
  needed; to sign with your team, choose it in Signing & Capabilities for the TriceMac target.
  Product > Archive makes a universal build.

Tests:

- `swift test` runs the library core's tests (`Sources/TriceCore`) on macOS, with Xcode or the
  Command Line Tools.
- The Trice scheme's tests run on a simulator. One generates a real H.264 movie and imports,
  decodes, plays, resumes, renames, re-imports after its copy is lost and removes it; a UI test
  opens and cancels the Files picker. Another downloads a video with the stand-in YouTube: accept
  the notice, paste a link, pick a quality, see the progress and find the video in the list.
- The TriceMac scheme's tests run the same media test on the Mac, inside the App Sandbox. They also
  check that quitting saves the position of the video that is playing, that a text field being
  edited keeps Space, the arrows, ⌫ and ⌘⌫ from the menus, that each menu item has its shortcut
  with the character AppKit matches to the key, where the library lives and that its copies stay
  out of Time Machine. Others take back and put back with Undo and Redo a removal (its copy waits
  until Undo is over), a move, Get Info's changes, Mark as Watched and a deleted folder; check that
  progress saved while playing stays in memory until a checkpoint, that rows keep their place while
  something plays, Remove Watched Videos, and each list's order. With generated songs and films they
  check that music and video take turns (a film sets the song aside with its queue and place, and
  Resume Music plays it on), the sleep timer and Stop After Current Item, Even Loudness's measured
  volume, a film's own subtitles in the player and their Undo, and the keys ⌥⌘←, ⌥⌘→, ↑ and ↓ on
  the video and a double-click on it. Through the stand-in YouTube they download a queue of links,
  reorder, cancel and resume it, open it again as after a relaunch, see a download that can't start
  wait for Retry while the next one goes on, and save a music video with its cleaned title; and they
  check that a second import waits for the first, that a file imported before is asked about, that
  failed imports go to the banner with Retry, and what a drop or a paste adds. With generated songs
  and a film they play a playlist's songs without rolling into the film, undo and redo a playlist's
  changes and a removal from it, play items put in with Play Next and Add to Queue (a film never joins
  a song's queue; a song waits in the music set aside), open the queue again after a relaunch, paused
  where it was, keep each list's layout, and read the rows' pictures from the thumbnail cache; that
  the arrows reach the grid with the focus; and the new menu items. Settings' choices are kept for the
  next launch: a list of films follows Play next video automatically until it has its own choice while
  music always plays on, the skips go as far as Settings says and the Controls menu says so, a
  download starts as Settings has it for its folder's kind and quality, and a focused control in the
  Settings window takes Space. The Dock menu names what plays, plays, pauses, goes to the next or
  previous song and resumes the music set aside. A song and a film with its subtitles and place go
  to another library as a Trice transfer, into folders of the same names and kinds, and are asked
  about when sent again; this test runs on the iPhone and iPad simulators too.
  UI tests open and cancel the Open panel from the toolbar, the File menu and ⌘O; download a video
  with the stand-in YouTube, as on the iPhone; make a folder with ⇧⌘N, import into it, move the item
  out with Move to and back by dragging it, and delete the folder keeping its item; and press the
  keys: Return plays, Space pauses, → skips, ⌘. closes the player, ⌘⌫ asks first, ⌘W closes the
  window and ⌘0 brings it back; and edit an item with ⌘I, undo it with ⌘Z, mark it as watched,
  remove it and bring it back with ⌘Z, and sort the list by title both ways. Others play a song,
  then a film, and resume the song from the player, the mini player and the Controls menu; add
  subtitles to a clip, find them in Get Info and set the sleep timer; paste three links with ⌘V,
  which open the download sheet and download one after another; show the list as a grid with ⌘2,
  where a click selects, ⌘A selects all, ← moves, Return and a double-click play and the item's menu
  has Play Next and Add to Queue, and go back to rows with ⌘1; make a playlist with ⌘N, add items
  to it from Item > Add to Playlist, take one out with ⌫ and put it back with ⌘Z, and see an item
  chosen Play Next in Playing Next (⌥⌘U); and open Settings with ⌘,, choose 30-second skips that
  the Controls menu then names, and open and cancel Item > Export….
- An iPhone and iPad UI test makes a folder, imports into it, moves the item out and back with the
  move sheet and deletes the folder keeping its item; another removes an item and brings it back
  with the banner's Undo, and marks it as watched with a swipe; another adds subtitles from an
  item's menu and finds them in Info; another makes a playlist with Add to Playlist… in an item's
  menu, opens it, shows it as a grid and plays an item with a tap; another opens Settings from the
  gear above the folders, turns Play next video automatically off, finds it off again, and finds
  Send to Another Device… in an item's menu; another plays a clip with a tap, at once, and on iPhone
  turns to landscape, where the video fills the screen without the navigation bar or the transport
  bar, which portrait brings back; another shares a YouTube link from Trice's own share sheet, a
  stand-in for Safari's and YouTube's, to Trice's share extension, declines iOS's "Open in “Trice”?"
  once, finds Open in Trice, accepts, and sees the download sheet with the link looked up; and
  another opens the extension's link with Settings open, which gives way to the download sheet.
  Imports in UI tests take a generated clip instead of the Files
  picker or the Open panel, and Add Subtitles… generated English subtitles
  (`TRICE_UI_TEST_IMPORTS=1`, debug builds only). A test on the simulators and the Mac imports a
  film with its SRT file, plays it and reads the subtitle's cue from the player.
- Test runs never open the real library, and never reach YouTube: the UI tests start the app with
  `TRICE_UI_TEST_YOUTUBE=1`, which in debug builds sends every request to a stand-in that serves
  generated media (`App/UITestYouTube.swift`). Release builds do not contain it.
- CI runs all of them with Xcode 26.3, on iPhone and iPad simulators and on macOS. It also builds a
  universal Release Mac app and checks its architectures, signature, entitlements and version, and
  that the hardened runtime is on in its settings.
- The README screenshots come from UI tests of their own, in the TriceScreenshots and
  TriceMacScreenshots schemes, which the Check workflow leaves out. A Debug build of the app
  first fills their library with five generated sample videos. The Screenshots workflow runs them
  on request (`gh workflow run screenshots.yml`) and uploads the pictures as artifacts.

## Library

Import MP4, MOV or M4V videos, and M4A, MP3, AAC, WAV, AIFF or FLAC music, through Files. Trice
reads each file with file coordination, so
iCloud Drive and other providers download it first, copies it into Application Support, checks
that the copy plays and shows its thumbnail, duration and size. A copy on the same volume is an
APFS clone, which is instant and takes no extra space. Any other copy needs room for the file plus
200 MB, shows its progress, can be cancelled and keeps going for a while if Trice is sent to the
background. Removing a video deletes Trice's copy and progress, and keeps the original file.

**Folders** keep music and films apart. The sidebar lists:

- **All**, every item, newest first, each with its folder;
- **Continue Watching**, the videos started and not watched to the end, outside Music folders;
- **Recently Added** and **Recently Played**, music and video, of the last 30 days;
- **Unwatched**, the videos not watched yet, started or not;
- **Unfiled**, the items in no folder;
- your **folders**, each a Music or a Video folder. A Music folder shows how many items it holds,
  a Video folder how many of its videos are unwatched, as Mail counts unread mail; the tooltip has
  both and the size of the folder's copies.

Folders are one flat list, and an item is in one folder or in none.

**Playlists** hold items from any folder, in the order you give them, below the folders in the
sidebar. An item can be in as many playlists as you like, once in each, and stays in its folder.

- **New Playlist** (⌘N on the Mac, the sidebar's button on iPhone and iPad) takes a name, unique
  among playlists, ignoring case. **Add to Playlist** in an item's menu (on the Mac also the Item
  menu) adds the selected items at the end, or makes a new playlist with them; on the Mac you can also
  drag items onto a playlist in the sidebar, and files dropped on it are imported and join it.
- In a playlist, drag items into another order (on iPhone and iPad in Select), or use Move Up and
  Move Down in their menu (on the Mac also the Item menu). **Remove from Playlist** (⌘⌫ and ⌫ there on the Mac, as Delete in Music,
  a swipe on iPhone and iPad) takes items out; they stay in the library. A playlist has no Sort By:
  its order is yours.
- Rename Playlist… and Delete Playlist are in a playlist's menu in the sidebar. Deleting one keeps
  its items. Every change to a playlist, making and deleting one too, can be undone.
- Removing an item from the library takes it out of its playlists; Undo puts it back in its places.
- Playing from a playlist plays its items of the started item's kind, as All does: a song plays the
  playlist's songs, a film its videos. Music never rolls into a film.

**As a grid.** View > as Grid (⌘2) on the Mac, or the grid button in the toolbar on iPhone and iPad,
shows the list on screen as large pictures; as List (⌘1) brings the rows back. Each list keeps its
own, as it keeps its order. On the Mac a click selects, ⌘-click and ⇧-click select several, ⌘A
selects all, the arrows move the selection (⇧ extends it), a double-click or Return plays, ⌫ removes
and an item's menu and dragging onto a folder or a playlist work as in the rows. On iPhone and iPad a
tap plays, and Select picks several.

**Pictures in the lists.** A row or a grid cell shows the item's artwork, such as a download's
YouTube thumbnail, or else a frame from a tenth of the way into its video. The frame is made once,
in the background and two at a time at most, from Trice's copy, which is only read, and kept in
`Artwork/Frames/` in the library, out of backups; Up Next, the mini players and Now Playing use the
same one. Each picture is read at the size it is shown and kept in memory, so scrolling back through
a long list decodes nothing again.

- **New Folder** takes a name and a kind. Names are unique, ignoring case, and up to 100
  characters. Edit Folder renames a folder or changes its kind.
- **Move to** puts the selected items in a folder or in Unfiled; on iPhone and iPad a swipe from a
  row's trailing edge offers it too, in a playlist as well. On the Mac you can also drag them
  onto a folder in the sidebar, and drop files from Finder on a folder to import them there.
- **Deleting a folder** asks first. Its items move to Unfiled, unless you choose to delete them
  too, which removes Trice's copies and their progress; your original files stay where they are.
- **Imports and downloads** go into the folder on screen, or into Unfiled from All, Unfiled or a
  smart view. On the Mac the Open panel has "Import into" to choose another folder; on iPhone and
  iPad a long press on Import offers the folders. The YouTube sheet has "Save to", and a download
  keeps its folder if Trice is relaunched before it finishes. A second import waits for the one
  running instead of being refused: the bar below the list says how many files wait, and its
  Cancel stops the import and those waiting.
- **Order:** a Video folder is sorted by title, numbers in numeric order, so a series is listed
  1, 2, 3; a Music folder in the order its items were added; All, Unfiled, Recently Added and
  Unwatched newest first; Continue Watching and Recently Played by what was played last; a playlist
  in its own order. Sort By
  (the toolbar, or View > Sort By on the Mac) offers Title, Date Added, Length and Last Played,
  each Ascending or Descending; each list keeps its own, and Next and Up Next follow the order on
  screen.
- **Watched.** A video played past 95% is watched: its row has a check mark and it starts from the
  beginning next time. Mark as Watched or Unwatched is in the item's menu (on the Mac also the Item
  menu) and, on iPhone and iPad, a swipe from the leading edge; either way the video starts from
  the beginning. Watched videos leave Continue Watching and Unwatched. Music is never watched.
- **Already there.** A file imported before, by its name and size or, renamed in Trice since, its
  content, is asked about first: Skip it and import the others, Import All (or Import Again) for a
  second copy, or Show in Library. Only a few small parts of a file are read for that, and a file
  in iCloud Drive that isn't downloaded is matched by its name and size alone.
- **Get Info** (⌘I on the Mac, Info on iPhone and iPad) edits the title, the artist or channel and
  the folder, and shows the kind, length, size, the dates the item was added, last played and
  watched, and where a download came from. Rename… (⇧⌘R) opens it too.
- **Subtitles.** A film's own SRT and WebVTT files go with it. Add Subtitles… (the Item menu or an
  item's menu on the Mac; an item's menu or the player's ⋯ menu on iPhone and iPad) adds them, and a
  subtitle file imported or dropped with its film goes with the film it is named for ("Film.en.srt"
  with "Film.mp4"), or the one film it came with; dropped on its own, it goes to the film playing or
  selected. Any encoding is read (UTF-8, UTF-16, Windows-1251 Cyrillic, Windows-1252), and the
  language comes from the file's name ("Film.en.srt", "Film.English.srt", "Film.pt-BR.srt") or else
  from the text. The player's own subtitle menu lists them next to any the film has itself; the one
  added last is shown, and a choice in that menu is kept for the next time. Get Info lists them,
  with Remove. They are kept as small subtitle movies in `Subtitles/`, backed up with the catalog,
  go with their film when it is removed, come back with Undo and stay when it is re-imported.
- **Storage.** Below each list a line says how many items it holds, the space their copies take,
  and its watched videos with the space they take. Remove Watched… there, in the Item menu or a
  folder's menu on the Mac, and in the list's menu on iPhone and iPad removes them in one step,
  after asking.
- **Undo.** Removing, moving, Get Info, Mark as Watched or Unwatched, Remove Watched, adding
  subtitles, editing or deleting a folder and every change to a playlist can be taken back: on the Mac with Edit > Undo (⌘Z),
  which names the change, and Redo (⇧⌘Z), for ten minutes for a removal; on iPhone and iPad with the
  banner's Undo, for a few seconds. A removed item's copy is deleted only when it can no longer come
  back, and at the latest when Trice quits.
- **Choosing is not playing.** On the Mac a click selects, and ⌘-click, ⇧-click and ⌘A select
  several; Play, a double-click, Return or Space plays. What plays stays in the player while you
  browse, select or move other items. On iPhone and iPad a tap plays, and Select picks several to
  move or remove.
- **Music and videos are kept apart.** Songs never resume where they stopped and never appear in
  Continue Watching. An item's kind is its folder's; in no folder, a sound file is music and a video
  file is a video.

For music named the way YouTube names videos, such as "Artist - Song (Official Video) [4K]", Get
Info suggests the song and the artist ("Song" by "Artist"), and Clean Up fills them in for Save.

**Problems that happen while you watch** never come as an alert over what plays. A file that
couldn't be imported, the repairs made when the library opened, or progress that couldn't be saved
show in a banner below the list, with Details and, when trying again can help, Retry. An alert is
only for something you just did, such as a move that failed.

Search finds titles, and artists or channels, in the list on screen. On iPhone its field is at the
top of the list, clear of the mini player at the bottom.

**While something plays** the lists hold still. Every five seconds of playback the position is kept
in memory, for that one item; the catalog is written when you pause, switch items, an item ends,
Trice leaves the screen or quits, and at the latest every 30 seconds. Rows keep their place until
playback pauses or stops: the item playing doesn't jump to the top of Continue Watching, or leave
Unwatched once it is watched. Whether each copy is on this device is checked at launch and after
imports, removals and restores only.

**The upgrade.** The first launch of this version files a library from before folders into two new
folders, Videos with every existing item and an empty Music folder, and shows once in Videos:
"Drag music videos to Music to play them as music". Nothing is lost: every title, position and
date is kept. The catalog is then version 2 of its format; an older Trice opens it read-only, and
the catalog as the older version left it is kept next to it as `library-v1-<time>.json`.

Each later format works the same way. Version 3 added sound files and channels; version 4 the date
each video was watched; version 5 each item's loudness, for Even Loudness, and a video's own
subtitles; version 6 adds playlists. A version 3 library is upgraded at the first launch with nothing
lost and nothing marked watched (Trice can't tell a finished video from one only opened), and the
catalog as it was stays next to it as `library-v3-<time>.json`; a version 4 library the same way,
kept as `library-v4-<time>.json`, and a version 5 library as `library-v5-<time>.json`.

Copies are kept out of iCloud and computer backups because they duplicate files you already have.
The list of videos and folders, with titles and progress, is backed up. After a restore, videos
without a copy show "Not on this device": re-import the file to keep its name, progress and folder,
or remove it.

`Sources/TriceCore` keeps the copies and an atomically written, versioned catalog:

- An import is copied under a staging name and becomes final only after the catalog is written.
  Launch completes or cleans up imports and removals that were interrupted.
- A catalog that cannot be read is kept as `library-damaged-*.json` and the library is rebuilt
  from its copies, which return as "Recovered video". Unusable entries are dropped the same way,
  and the original catalog is kept before it is rewritten. A folder that can't be read is dropped
  and its items become Unfiled; an empty or duplicate folder name is changed.
- A catalog saved by a newer version of Trice opens read-only: videos play, nothing is written.
- A playlist that can't be read is dropped, a name that is empty, too long or taken is changed, and a
  playlist keeps only the items the library has, each once; its items are never lost over it.
- What plays is kept next to the catalog as `queue.json` (see Playing).

## Mac app

- **Window:** the sidebar with All, the smart views, Unfiled, the folders and the playlists; the
  chosen list in the middle, as rows or as a grid, with search at the top of the sidebar, as List or
  as Grid and Sort By in the toolbar and the status line below; the player on the right, its
  transport bar with Playing Next. With nothing playing, the selected item shows with Play.
- **Import:** File > Import… (⌘O), the toolbar button, drop files on the window or on a folder,
  paste files copied in Finder (⌘V), or open them with Trice from Finder's Open With or by dropping
  them on its Dock icon (Trice never becomes the app that opens them by default).
- **Links:** a YouTube link dragged from a browser onto the window or a folder, or pasted with ⌘V
  outside a text field, opens the download sheet with the link filled in and looked up; several
  links are queued together.
  Import works as on iPhone: progress and Cancel below the list.
- **Player:** AVKit's player with its inline controls: play or pause, skips of 15 seconds, the
  position, the speed, Picture in Picture, AirPlay and the volume. Full Screen and Close are in the
  toolbar; ← and → skip as far as Settings says, 10 seconds at first.
- **Settings** (Trice > Settings…, ⌘,): see Settings below.
- **The Dock icon's menu** names what plays, its title and its artist or folder, with Play or Pause,
  Next and Previous, as Music's does, and Resume Music or Resume Video while something waits. With
  nothing in the player, Play plays the item selected in the window.
- **Quitting:** ⌘Q or logging out saves the position of the video that is playing, in the window or
  in Picture in Picture, and cancels a running import. Closing the window keeps Trice running, as
  Music and TV do: a video in it pauses where it is, and the Dock icon, Window > Trice or ⌘0 bring
  the window back. When macOS restores windows, the window comes back with its size, position,
  list and the item that was in the player.
- **Sandbox:** Trice runs in the App Sandbox with the hardened runtime. It can read only the files
  you pick or drop, write only where you export a transfer, and connects out only for YouTube
  downloads. Builds signed to run locally, CI's
  and those of `make app`, are signed ad hoc and keep the hardened runtime. The library is in the
  app's container, at
  `~/Library/Containers/com.jobloom.trice/Data/Library/Application Support/Trice/` (`library.json`
  and the `Media` folder). Copies are kept out of Time Machine, like iCloud backups on iPhone; the
  list of videos is backed up.

### Keyboard

Every shortcut is in a menu, and works with the focus in the sidebar, the list, the grid or the
video. While you type in the search field, a folder or playlist name, Rename or the YouTube link,
Space, the arrows, Return, ⌫ and the ⌘-arrows edit the text instead; in a sheet, Return and Esc press
its buttons. With the focus in the grid the arrows move the selection, as in Finder, and ⌥⌘← and ⌥⌘→
skip.

| Key | Command | Menu |
| --- | --- | --- |
| Space | Play or pause; with nothing in the player, play the selected item | Controls |
| Return | Play the selected item (a video resumes where it stopped); during Up Next, play it now | Item |
| ⌘← ⌘→ | Previous or next item in the queue; Previous starts the item again after 3 seconds | Controls |
| ← → | Skip back or forward 10 seconds, or as far as Settings says; in the grid, the item before or after | Controls |
| ⌥⌘← ⌥⌘→ | The same skips, also while you type in a text field | Controls, as ← → |
| ↑ ↓ | Move through the list, or the grid's rows; playback goes on | |
| ↑ ↓ on the video | Volume up or down, when the video has the focus or fills the screen | Controls, as ⌘↑ ⌘↓ |
| ⌘R | Repeat: off, all, one | Controls |
| ⌘] ⌘[ | Faster or slower, by a quarter, from half to double speed | Controls |
| ⌘↑ ⌘↓ | Volume up or down by a tenth; Trice keeps the volume | Controls |
| ⌥⌘↓ | Mute or unmute | Controls |
| ⌘L | Go to the item playing in its list | Controls |
| Esc | Cancel Up Next's countdown, or leave full screen | Controls |
| ⌘. | Stop: close the player | Controls |
| ⌃⌘F, double-click the video | Full screen with the player alone, or back | View |
| ⌘F | Find in the list on screen | Edit |
| ⌘O | Import into the folder on screen | File |
| ⇧⌘D | Download from YouTube into the folder on screen | File |
| ⌘V | Paste: YouTube links open the download sheet, files copied in Finder are imported | Edit |
| ⌘N | New playlist | File |
| ⇧⌘N | New folder | File |
| ⌘1, ⌘2 | The list as rows, or as a grid of large pictures | View |
| ⌥⌘U | Show or hide Playing Next: what plays after the item playing | View |
| ⌘I | Get Info: edit the title, artist and folder | Item |
| ⇧⌘R | Rename the selected item (Get Info, with the title) | Item |
| ⌘Z, ⇧⌘Z | Undo or redo a removal, a move, Get Info, Mark as Watched, subtitles, a folder's or a playlist's change | Edit |
| ⌘⌫, ⌫ | Remove the selected items, after one confirmation; in a playlist, take them out of it | Item |
| ⌘A, ⌘-click, ⇧-click | Select several items, in the list or the grid | Edit |
| ⌘W | Close the window; Trice keeps running, and music keeps playing | File |
| ⌘0 | Show the window again | Window |
| ⇧⌘M | Open or close the mini player | Window |
| ⌃⌘S | Show or hide the sidebar | View |
| ⌘, | Settings | Trice |

Shuffle, Play Next Automatically, Even Loudness, the Sleep Timer, Stop After Current Item and
Resume Music (or Resume Video) are in the Controls menu too; Play Next, Add to Queue, Add to Playlist,
Add Subtitles…, Send to iPhone or iPad… and Export… in the Item menu. In the Settings window, with
Full Keyboard Access on, Space, the arrows and Return work the control that has the focus. The
media keys (F7, F8, F9), Control Center and headphones play, pause and go to the previous or next
item.

## Playing

Playing an item makes the list it was started from its queue, fixed as it was shown then:

- Started in a folder, the queue is that folder, in the folder's order. Nothing from another folder
  ever plays.
- Started in All, Unfiled, Continue Watching or a playlist, it is that list's items of the same
  kind. Music never rolls into a film, and a film never rolls into music.
- **Next** (⏭, ⌘→, the media keys) plays the next item; **Previous** (⏮, ⌘←) starts the item again
  when it is more than 3 seconds in, else plays the one before. Items not on this device are skipped.
- **When an item ends**, also when it is skipped or scrubbed to its end: music goes straight on. A
  video shows **Up Next** with the next title and picture, counts down five seconds and plays it;
  Play Now (Return) plays it at once. Cancel (Esc) and Play/Pause (Space) stop the countdown, and
  moving back before the end takes Up Next away. A finished video played again starts from its
  beginning. Each list has **Play Next Automatically**; off, playback stops and offers the next
  item. Until it is turned on or off for a list, in the transport bar or the Controls menu, a list of
  videos follows Settings' Play next video automatically, on at first, and music always plays on. At the end of the list, with Repeat off, playback stops.
- **Shuffle** and **Repeat** (off, all, one; ⌘R) belong to the list, as its order does, and are
  kept for it.
- **Play Next** and **Add to Queue**, in an item's menu (on the Mac also the Item menu), put items
  from any list after the item playing, before the list goes on, as in Music: Play Next before those
  added already, Add to Queue after them. Once the list goes on, it goes on where it was. Only items
  of the kind playing join its queue; a song chosen while a film plays waits in the music set aside,
  and plays next when Resume Music plays it on. With nothing in the player there is no queue to add
  to: play something first, as in Music.
- **Playing Next** (the transport bar's list button, or View > Show Playing Next, ⌥⌘U, on the Mac)
  shows the item playing, the items put in with Play Next and Add to Queue, which you can reorder,
  take out (⌫ on the Mac, a swipe on iPhone and iPad) or Clear, and then the rest of the list. A
  double-click, or a tap on iPhone and iPad, plays an item at once; the transport bar counts those
  waiting ("3 of 12 · 2 next").
- **After quitting**, the queue comes back as Music's does: the next launch opens the player, paused,
  at the item and the place it was at (a video where the catalog says it stopped), with the items
  added and what was set aside. On iPhone it waits in the bar at the bottom of the lists. It is kept
  next to the catalog as `queue.json`; closing the player, or a queue played to its end, leaves
  nothing to open.
- One player plays every item, so full screen, Picture in Picture, the volume and the speed carry
  over to the next item. Videos resume where they stopped; a finished video and every song start
  from the beginning.
- **Music:** an item without a picture shows its artwork, title, channel and a position slider,
  with buttons that skip back and forward as far as Settings says.
  Music keeps playing while you browse, when the Mac window is closed (Trice keeps running) and on
  iPhone and iPad in the background, music videos included. Window > Mini Player (⇧⌘M) on the Mac,
  and a bar at the bottom of the lists on iPhone, keep the controls at hand.
- **Music and video take turns.** A video started while music plays, or is paused in the player,
  pauses the music and keeps it, with its queue, its list's Shuffle and Repeat, the song and where
  it was: the mini player (on the Mac its window, on iPhone the bar) shows it below what plays, with
  **Resume Music** and Close. Resume Music is also in the player's transport bar, at the end of the
  video's list, in the Controls menu and, once the player is closed, where it was; it plays the song
  on from where it stopped and sets the video aside in turn, as Resume Video. Music started while a
  video plays keeps the video's place the same way. What waits goes only when another item of its
  kind is played, it is closed, or its item leaves the library.
- **Sleep timer:** from 5 minutes to 2 hours, in the Controls menu, the transport bar and the mini
  players: when the time comes the sound fades out over five seconds and playback pauses. **Stop
  After Current Item**, there too, lets the item playing end and stops, offering the next one. Both
  carry on from one item to the next until they act or are turned off.
- **Even Loudness**, on at first (the Controls menu on the Mac, the player's ⋯ menu on iPhone and
  iPad), plays everything at about the loudness YouTube plays it at: an item louder than YouTube's
  -14 LUFS is turned down by as much, through the item's own sound, so the volume you set stays as
  it is; a quieter one, as most films are, plays as it is, since nothing is made louder. A YouTube
  download keeps the loudness YouTube states for it. Any other item is measured once in the
  background from Trice's copy, which is only read, as ITU-R BS.1770 measures loudness, shortest
  first, and the measure is kept in the catalog.
- **Now Playing:** Control Center, the lock screen, the Mac's Now Playing and the media keys and
  headphones show the title, channel and artwork, and play, pause, go to the previous or next item
  and seek.
- **Pictures:** a video without artwork, such as an imported file or a download from an earlier
  version, shows a frame from a tenth of the way in, in the lists, Up Next, the mini players and Now
  Playing. The frame is made once in the background from Trice's copy, which is only read, and kept
  in `Artwork/Frames/` in the library, out of backups (see Pictures in the lists).

## Player

The native AVKit player provides seeking, playback speed, full screen, AirPlay, available embedded
subtitles and alternate audio, and Picture in Picture on supported devices. Picture in Picture keeps
playing after you leave the player and brings you back to it when restored. Below it, the transport
bar has Previous, Play or Pause and Next, the queue's Shuffle, Repeat and Play Next Automatically,
the sleep timer, where the item is in the queue, and Resume Music or Resume Video while something
waits. A double-click on the video goes full screen and back. The only controls that look like Previous and Next are the
transport bar's, and they change the item; the player's own skip buttons show their seconds. On the
Mac the player uses AVKit's inline controls, whose skips are 15 seconds (← and → skip as Settings says), as its
floating controls' ◀◀ and ▶▶ only scan. The toolbar's Full Screen, or View > Enter Full Screen
(⌃⌘F), shows the player alone, and Esc leaves. On iPhone and iPad the transport bar names the item
(a song's panel does, with its artwork), so the navigation bar above holds only Back and the item's
menu. On an iPhone in landscape the video fills the screen with the player's own controls, as in
the TV app: the navigation bar, the status bar and the transport bar make way, Up Next still counts
down over the video, and turning back to portrait brings them back. A song keeps its panel there,
its artwork beside its title and position. Other apps' audio stops only
when playback starts, and can resume when it ends. The volume, set with the player's slider or ⌘↑
and ⌘↓, is kept for the next item and launch. Progress saves every five seconds, when the app leaves
the foreground and when playback ends. Codec and track availability depend on the file and device;
a film's own subtitle files are listed in the player's subtitle menu (see Subtitles under Library).

## Settings

Trice > Settings… (⌘,) on the Mac, and the gear above the folders on iPhone and iPad. Each choice
is kept at once.

- **Play next video automatically**, on at first: a finished video counts down five seconds to the
  next one; off, the next one waits for Play. It is the choice of every list of videos that has
  none of its own: Play Next Automatically, turned on or off for a list in the transport bar or
  the Controls menu, stays that list's. Music always plays on. Lists from an earlier version keep
  Play Next Automatically off where it was turned off, and otherwise follow this setting.
- **Skips:** 5, 10, 15, 30, 45 or 60 seconds, 10 at first, for ← and → and Controls > Skip Back and
  Skip Forward on the Mac (the menu names it, "Skip Forward 30 Seconds") and the skip buttons of an
  item without a picture. The player's own skip buttons are AVKit's: 15 seconds on the Mac, 10 on
  iPhone and iPad.
- **Even Loudness**, as in the Controls menu and the player's ⋯ menu.
- **Downloads:** what the download sheet starts with for each kind of folder, at first Audio only
  for a Music folder and the video for a Video folder or Unfiled; the video quality it starts with,
  the best or a resolution (a quality chosen in the sheet becomes the new one); and on iPhone and
  iPad, Download over cellular.

## Sending to another device

Items or a whole folder go to an iPhone, iPad or Mac with Trice as a **Trice transfer**, a
"Name.trice" package that AirDrop and Files carry as one document and Trice there imports.

- **On the Mac:** Item > Send to iPhone or iPad… (also in an item's menu, and a folder's menu in the
  sidebar for the whole folder) opens AirDrop with it; Export… saves it where you choose, such as
  iCloud Drive, to open on the iPhone from the Files app.
- **On iPhone and iPad:** Send to Another Device… in an item's or a folder's menu, or the player's ⋯
  menu, opens the share sheet: AirDrop, or Save to Files.
- **Receiving:** AirDrop opens a transfer in Trice; one in Files, or in Finder on a Mac, opens with
  Trice, and Import (⌘O, File > Import…, or a drop on the window) takes one too. Each item goes into
  the library's folder of the same name, or a new folder of the same kind (Music or Video), or
  Unfiled, with its title, artist or channel, YouTube link, artwork, loudness, its own subtitles
  and, for a video, where it was and whether it was watched. Items the library has already are
  asked about first, as for any import, so sending a folder again adds only what is new. Then the
  first item shows in its list; on the Mac the library window opens for it if it was closed. On
  iPhone and iPad the copy iOS puts in Trice's own inbox, for a transfer opened from AirDrop or
  another app, is deleted once it is imported; any other transfer, one opened from Files or Finder
  too, stays where it is.
- A transfer holds Trice's own copies: on the same disk each file is a clone, so making one takes no
  time and no space. It is packed in Trice's temporary folder, which the next launch empties.
  `Contents.json` inside lists the items; Trice reads only regular files inside the package.

## YouTube downloads (personal use only)

Trice can download ordinary public YouTube videos into the library for your own personal viewing.
It is for personal use only and will never be submitted to the App Store: YouTube's terms don't
allow downloading outside YouTube's own features. Respecting those terms and the copyright of each
video is your responsibility. Trice shows this notice before the first download.

Choose **Download from YouTube** in the toolbar (on the Mac also File > Download from YouTube…,
⇧⌘D). Accept the notice once, paste a link and choose Find Video, pick a quality and choose
Download. On the Mac a link dropped on the window or pasted with ⌘V opens the sheet ready; on iPad
a link dragged from Safari does. On iPhone and iPad, **Download over cellular**, in the same sheet
and in Settings, is off at first, so downloads wait for Wi-Fi.

**Share to Trice** (iPhone and iPad). In Safari, on a YouTube video's page, or in the YouTube app,
tap Share and choose Trice. iOS asks "Open in “Trice”?", as it does whenever an extension opens an
app; choose Open, and Trice opens with the download sheet, the link filled in and looked up, to save
into the folder on screen. Choose Cancel, and the extension shows the link with Open in Trice, to
ask again, and Copy Link, to paste in the sheet yourself. Any app that shares a link or text with
links works the same way, several links at once too; a page that isn't a YouTube video says so and
leaves you where you were. Trice's share extension (`Share/`) hands the links to the app in a link
of Trice's own, `com.jobloom.trice://download?v=<video ID>`, so it needs no App Group or other paid
capability, and it keeps nothing. The sheet downloads nothing until you choose Download, so a web
page that opens such a link can only fill it in.

- **Saved as.** The sheet shows the title and artist the item is saved with, to change before
  downloading. For music, the sound alone or a Music folder, Trice suggests them cleaned:
  "Artist - Song (Official Video) [4K]" becomes "Song" by "Artist", and a "Topic" or VEVO channel
  names the artist. Use YouTube's puts YouTube's own back.
- **Already there.** A video downloaded before says "Already in ⟨folder⟩" with Show, and Download
  becomes Download Again; one that is downloading or waits to says so too.
- **One at a time, the rest wait.** Download stays available while a download runs: the next one
  waits its turn below the list, with Move Up, Move Down and Remove, and Download Next in its menu.
  Cancel stops the running one, keeps what it downloaded for Resume, and the next one starts.
  Resume puts a stopped download next in line. The queue, with the download that was running, goes
  on after Trice is opened again.
- **Several links at once.** Links pasted together, or dropped from a browser, are listed in the
  sheet and queued with one Download, each in the quality chosen last (or the best below it), or as audio only
  with a cleaned title; those the library or the downloads have already are left out.
- **Problems stay in their row.** A download that can't start, such as a video YouTube refuses,
  says why and waits for Retry while the others go on; one that stops says why next to Resume and
  Remove. Nothing interrupts what plays.
- **When one finishes** while Trice's library isn't in front, a notification says so, and opening it
  shows the item; one that stops says so too. The Dock icon (the app icon on iPhone and iPad) counts
  the downloads still to do. Trice asks for permission at the first download.

- Trice never signs in to YouTube and sends no cookies. Like a browser, it uses the anonymous
  visitor ID YouTube issues with its first answer, and keeps it in memory for that run only.
- It refuses, with a plain message:
  - DRM-protected videos (Widevine, FairPlay, PlayReady);
  - purchases, rentals and Premium-only content;
  - private, members-only and age-restricted videos.
- **Video or Audio only.** The sheet starts with the folder on screen as Save to, and with what
  Settings has for that kind of folder: at first Audio only for a Music folder, and the video for a
  Video folder or Unfiled.
  - Video: a quality from those your device can play, up to 1080p in H.264 on every device and up
    to 2160p (4320p where offered), 60 fps and HDR in AV1 on devices with an A17 Pro, M3 or later
    chip. Picture and sound are combined into one MP4 without re-encoding. The quality chosen last,
    in the sheet or in Settings, is chosen again when the next video has it, and otherwise the best
    one below it; at first, the best.
  - Audio only: YouTube's AAC sound, about 128 kbps or 1 MB a minute, saved as M4A without
    re-encoding or a picture.
- Downloads resume after a failure or a cancel; on iPhone and iPad they continue in the
  background.
- A finished download enters the library like an import, with the title and artist chosen in the
  sheet (the channel, unless changed), its YouTube link, its thumbnail, which shows as its artwork
  and in Now Playing, and the loudness YouTube states for its sound, for Even Loudness.

The engine is in `Sources/TriceCore/Download`; the [design note](docs/downloader.md) explains it.
`swift run trice-youtube-check <link>` tries one real video by hand and deletes it afterwards.

From the network this was built on, YouTube answers a first request with "Sign in to confirm
you're not a bot" and issues an anonymous visitor ID. Trice asks once more with that ID, as a
browser does, and a second bot check is final. A request made that way by hand was answered with
playable streams. The first full download by hand played but was saved twice as long as the video,
because YouTube's streams state their full length in a way AVFoundation counts twice. Trice now
repairs that before combining, and refuses a file longer than the video. The check is to be run
again on the repaired build.
The engine and the screens are tested against a stand-in YouTube.

## Device checklist before release

Simulators and the core tests do not cover these. Run them from Xcode on an iPhone and an iPad.

1. Import from On My iPhone, from iCloud Drive with the file not yet downloaded, from another
   file provider and, on iPad, from a USB drive.
2. Import a multi-gigabyte file from iCloud Drive or a USB drive: the progress bar moves, Cancel
   stops it, and Trice's size in Settings > General > iPhone Storage does not grow afterwards.
3. Start a large import and switch to another app for a minute: the import finishes or is
   cancelled, and nothing is left behind after relaunch.
4. With the device nearly full, import a large file from a USB drive: the free-space message
   appears and nothing is written.
5. In Settings > [your name] > iCloud > Manage Storage > Backups, Trice's backup stays small
   after importing large videos. If a spare device is available, restore a backup to it: videos
   show "Not on this device", and Re-import keeps their names and progress.
6. Play a 4K HEVC video, a two-hour video, a file with several audio tracks and embedded
   subtitles, and a file with a codec the device cannot play (it should say so). Try AirPlay and
   the speed menu.
7. Play music in another app, then browse Trice's folders: the music keeps playing. Tap a video:
   the music stops. Go back to the list: the music can resume.
8. Play a Music folder and lock the device: songs, music videos included, keep playing one after
   another; the lock screen and Control Center show the title, channel and artwork, and previous,
   next and AirPods' controls work. Unlock: the mini player at the bottom of the lists shows it.
9. Picture in Picture: start it and go back to the list (it keeps playing), restore it (the
   player comes back), close it from the list (Continue watching shows the saved time), and swipe
   home during playback (it starts automatically). On iPad, pick another video while it plays.
10. Play to a known time, force-quit Trice and relaunch: playback resumes within five seconds of
    that time. A finished video reopens at the beginning.
11. Remove the video that is open on iPhone (you return to the list); rename one to an empty name
    (Save stays disabled). Make a folder, select several videos with Select, move them into it,
    and delete it keeping its videos: they are in Unfiled.
12. iPad: rotation, Split View, Slide Over, Stage Manager and a hardware keyboard.
13. VoiceOver: rows read the title, duration and progress, missing videos say so, and finished
    imports are announced.
14. Once YouTube answers this network (see YouTube downloads above), download a Creative Commons
    video and lock the device for a minute: it keeps downloading and is in the library afterwards.
    Force-quit Trice during a download: after relaunch it is listed with Resume and Remove.
15. With Download over cellular off, start a download on cellular data only: it waits; turn on
    Wi-Fi and it continues.
16. Remove a video: a banner offers Undo for a few seconds, and Undo brings it back with its
    progress. Swipe a video from the leading edge to mark it watched; Info changes its title,
    artist and folder.
17. Add Subtitles… to a film with an SRT file from Files: the player's subtitle menu lists it by its
    language and shows it; choose Off, leave and play the film again: they stay off. Info lists the
    subtitles with Remove.
18. Play a song, then tap a video: the song stops and the bar at the bottom of the lists keeps it
    with Resume Music; close the video and tap Resume Music: the song plays on from where it was.
19. Set the sleep timer to 5 minutes and lock the device with music playing: the sound fades out and
    playback pauses.
20. On iPad, drag a YouTube link from Safari onto the library: the download sheet opens filled in.
    Queue several downloads and lock the device: they download one after another, a notification
    says when each finished, and the app icon counts those still to do.
21. Make a playlist from Add to Playlist… in an item's menu, add a song and a film from two folders,
    and reorder it in Select. Play the song: the playlist's songs play on with the screen locked and
    the film never comes. Play a song, choose Play Next on another one, and open Playing Next from the
    player: it is listed first; force-quit Trice and open it again: the song waits in the bar,
    paused, with the one added.
22. Show a Video folder as a grid with the toolbar's button, in portrait and landscape and on iPad in
    Split View: the pictures fill two or more columns, a tap plays, and Select picks several.
23. Open Settings from the gear above the folders: turn Play next video automatically off and play a
    film in a Video folder: at its end the next one waits for Play; a song in a Music folder still
    goes on to the next. Set the skips to 30 seconds and play a song without a picture: its buttons
    skip 30 seconds. Set Music folders to Video and open the download sheet in a Music folder: it
    starts with the video.
24. On the Mac, AirDrop a Music folder to the iPhone (the folder's menu, Send to iPhone or iPad…):
    Trice opens and imports the songs into a Music folder of the same name, with their titles,
    artists and artwork, and nothing is left in Files. Send the folder again: Trice asks about the
    songs it has, and Skip adds none. From the iPhone, Send to Another Device… a film with subtitles
    to the Mac: Trice there imports it into its folder, with its subtitles and where it was.
25. In Safari, on a YouTube video's page, tap Share (in Safari's compact layout it is under ⋯) and
    choose Trice, then Open when iOS asks "Open in “Trice”?": Trice opens with the download sheet,
    the link filled in and looked up. Do the same from the YouTube app's Share button, with Trice not
    running, and from a note with two links: both are queued. Choose Cancel once: the extension
    offers Open in Trice and Copy Link. Share a page that isn't a YouTube video: Trice says so, and
    you stay in Safari.
26. Tap a film in a Video folder: it plays at once. Turn the iPhone to landscape: the video fills the
    screen with the player's controls, and at its end Up Next counts down over it; turn back to
    portrait: the transport bar and the navigation bar are back. Play a song in landscape: its
    artwork is beside its title and position. Swipe a row from the trailing edge, also in a playlist:
    Move is there. Try it on a Pro Max or Plus iPhone too, which has room for the lists beside the
    player in landscape.

## Mac checklist before release

The Mac tests do not cover these. Run them from Xcode on a Mac, ideally on both Apple silicon and
Intel.

1. Import with ⌘O and by dropping files from Finder: from your home folder, an external drive and
   iCloud Drive with the file not yet downloaded. Drop a file that is not a video: Trice says so.
   Drop files on a folder in the sidebar: they are imported into it.
2. With the focus in the sidebar, in the list and on the video, press Space, ← and →, ⌘↑ and ⌘↓.
   Type in the search field, a folder name and Rename: Space, the arrows, ⌫ and ⌘⌫ type, move the
   caret or delete there, and the video neither pauses nor skips.
3. Select a few hundred items with ⌘A or ⇧-click and drag them onto a folder: they all move, and
   the video that is playing goes on.
4. Picture in Picture: start it, switch to another app, then restore it; also close it from its
   window. Continue Watching shows the saved time.
5. Full screen: the toolbar's Full Screen, the green window button and ⌃⌘F; the player's controls
   have no ◀◀ or ▶▶ there either. Leave with Esc and keep watching.
6. Play to a known time and press ⌘Q; relaunch: playback resumes at that time. Close the window
   instead: the video pauses, Trice keeps running and ⌘0 brings the window back with it.
7. Turn off System Settings > Desktop & Dock > Close windows when quitting an application, quit and
   relaunch: the window keeps its size, position, list and the item in the player.
8. Run `tmutil isexcluded` on the `Media` folder in the container: it is excluded; `library.json`
   is not.
9. VoiceOver: sidebar rows read each list's name and count, list rows the title, duration and
   progress, and finished imports are announced.
10. Once YouTube answers this network, download a Creative Commons video from a Release build
    signed with your team: the sandbox lets it connect, and the video plays from the library.
11. Install over a build from before folders: every video is in Videos, next to an empty Music
    folder, with its title and progress, and `library-v1-<time>.json` is next to `library.json`.
12. Play a Music folder and close the window with ⌘W: the music keeps playing. The media keys pause
    and go to the next song, the Now Playing menu shows its title and artwork, Window > Mini Player
    (⇧⌘M) controls it, and ⌘0 brings the window back.
13. Play a film in a Video folder to its end, in full screen (⌃⌘F): Up Next counts down five seconds
    and the next film plays, still full screen. Press Esc during a countdown: it stops, and Play Now
    plays the next film.
14. Install over a build with catalog version 3: nothing is lost or marked watched, and
    `library-v3-<time>.json` is next to `library.json`. Watch a film past 95%: it has a check mark,
    leaves Continue Watching and Unwatched once paused, and its Video folder's badge goes down.
15. Remove a video, wait a minute and press ⌘Z: it comes back with its progress and plays. Remove it
    again and quit: the container's `Media` folder no longer has its copy. Move items, change Get
    Info and delete a folder, then undo each with ⌘Z and redo with ⇧⌘Z.
16. Play a video from Continue Watching sorted by Last Played and browse the list: no row moves
    while it plays; pause, and it goes to the top. Launch with `log stream --predicate 'process ==
    "Trice"'` running: there is no "notification post rate" warning.
17. Install over a build with catalog version 4: nothing is lost, and `library-v4-<time>.json` is
    next to `library.json`.
18. Play a song in a Music folder with the mini player open, then double-click a film: the song stops,
    and the mini player keeps it below the film with Resume Music; Resume Music plays it on from where
    it was, and the film waits with Resume Video.
19. Drop a film and its SRT file ("Film.mp4", "Film.en.srt") on a folder: the film comes with its
    subtitles, which the player's subtitle menu lists as English. Add Subtitles… a Windows-1251
    Russian SRT: it reads as Russian. Choose Off there and play the film again: they stay off.
20. Play a loud music video and a quiet song one after the other: about as loud; turn Even Loudness
    off in Controls and the loud one is louder.
21. Controls > Sleep Timer > 5 Minutes: the sound fades and playback pauses. Stop After Current
    Item: the song ends and the next one is offered, not played.
22. Type in the search field and press ⌥⌘→: the video skips 10 seconds. Click the video and press ↑
    and ↓: the volume changes. Double-click the video: full screen, and again: back.
23. Paste a YouTube link with ⌘V in the list, and drag one from Safari onto a folder: the download
    sheet opens filled in, into that folder. Paste three links at once: they download one after
    another; reorder the waiting ones and cancel the running one, then quit and reopen Trice: the
    queue goes on. Download a video twice: the sheet says "Already in ⟨folder⟩" with Show.
24. Open a video with Trice from Finder's Open With, and drop a song on the Dock icon: each is
    imported into the list on screen. Import a file a second time: Trice asks first. Import a text
    file while a film plays: the banner below the list says so, and nothing interrupts the film.
25. Allow notifications at the first download, then switch to another app: when the download
    finishes a notification says so, and opening it shows the item; the Dock icon counts the
    downloads still to do.
26. Make a playlist with ⌘N and drag a song and a film onto it from two folders; reorder it by
    dragging, and take one out with ⌫, then ⌘Z. Play the song: the playlist's songs play on and the
    film never comes. Choose Play Next on a song in another folder, open Playing Next (⌥⌘U), reorder
    and take out what was added. Quit with ⌘Q and open Trice again: the song is in the player, paused
    where it was, with the one added.
27. Show a Video folder of a few hundred items as a grid (⌘2): the pictures are there at once once
    they were read, scrolling stays smooth, a click selects, ⇧-click and ⌘-click select several, the
    arrows (also with ⇧) move the selection, ⌘A selects all, Return and a double-click play, ⌫ asks
    before removing, and the selection drags onto a folder or a playlist. ⌘1 goes back to rows.
28. Launch with a library of videos without artwork and `log stream --predicate 'process == "Trice"'`
    running: the rows' frames are made a few at a time, once, and the next launch shows them at once
    with no burst of decoding.
29. Trice > Settings… (⌘,): turn Play next video automatically off; a film at its end waits for Play,
    unless Controls > Play Next Automatically was turned on for its list. Choose 30-second skips: ←
    and → skip 30 seconds, and Controls says Skip Back 30 Seconds. With Full Keyboard Access on, Tab
    to a checkbox in Settings and press Space: it toggles, and nothing pauses.
30. Right-click Trice's Dock icon while a song plays: its title and artist, Pause, Next and Previous;
    each does what it says. Play a film: the menu offers Resume Music.
31. Select a few songs and choose Item > Send to iPhone or iPad…: AirDrop opens, and the iPhone
    imports them into the same folders. Choose Export… and save to iCloud Drive: on the iPhone, open
    the file from the Files app: Trice imports it. Double-click a transfer in Finder: Trice imports it
    and the file stays where it is.

This milestone covers the local-video workflow selected for #1. Transfer and sync need separate
design and device validation.

Platform references: [AVPlayerViewController](https://developer.apple.com/documentation/avkit/avplayerviewcontroller),
[Files import and security-scoped access](https://developer.apple.com/documentation/swiftui/view/fileimporter(ispresented:allowedcontenttypes:allowsmultipleselection:oncompletion:)),
[excluding files from backups](https://developer.apple.com/documentation/foundation/optimizing-your-app-s-data-for-icloud-backup).
