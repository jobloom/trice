# Trice

A local-video library and player for iPhone, iPad and Mac.

The first milestone is importing files, organizing a private on-device library and resuming
playback with native controls. Development is tracked in [issue #1](https://github.com/jobloom/trice/issues/1).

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
session and list rows that the Mac app builds too; `Mac/` holds the Mac window, menus and player.

## Install on a Mac

Every check run on `main` keeps the universal Release app it built and verified, signed to run
locally, for 90 days. No Xcode is needed:

```sh
cd "$(mktemp -d)" && gh run download -R jobloom/trice -n Trice-mac "$(gh run list -R jobloom/trice -w Check -b main -s success -L 1 --json databaseId -q '.[0].databaseId')" && ditto -x -k Trice-mac.zip ~/Applications && open ~/Applications/Trice.app
```

Quit Trice first when replacing an installed copy. Your library stays where it is: it lives in the app's
container, not in the app.

## Build and test

Open `Trice.xcodeproj` in Xcode 26 or later. No server, account or API key is needed; only YouTube
downloads use the network. The version of both apps is set in `Config/Version.xcconfig`; the icons in
`App/Assets.xcassets` are placeholders.

- **iPhone and iPad:** choose the Trice scheme and a simulator, then run. For a physical device,
  choose your development team in Signing & Capabilities.
- **Mac:** choose the TriceMac scheme and My Mac, then run. It signs to run locally, so no team is
  needed; to sign with your team, choose it in Signing & Capabilities for the TriceMac target.
  Product > Archive makes a universal build.

Tests:

- `swift test` runs the library core's tests (`Sources/TriceCore`) on macOS with Xcode's toolchain.
- The Trice scheme's tests run on a simulator. One generates a real H.264 movie and imports,
  decodes, plays, resumes, renames, re-imports after its copy is lost and removes it; a UI test
  opens and cancels the Files picker. Another downloads a video with the stand-in YouTube: accept
  the notice, paste a link, pick a quality, see the progress and find the video in the list.
- The TriceMac scheme's tests run the same media test on the Mac, inside the App Sandbox. They also
  check that quitting saves the position of the video that is playing, that the search and rename
  fields keep ⌘←, ⌘→ and ⌘⌫, that each menu shortcut uses the character its key sends, where the
  library lives and that its copies stay out of Time Machine.
  A UI test opens and cancels the Open panel from the toolbar, the File menu and ⌘O; another
  downloads a video with the stand-in YouTube, as on the iPhone.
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

Import MP4, MOV or M4V videos through Files. Trice reads each file with file coordination, so
iCloud Drive and other providers download it first, copies it into Application Support, checks
that the copy plays and shows its thumbnail, duration and size. A copy on the same volume is an
APFS clone, which is instant and takes no extra space. Any other copy needs room for the file plus
200 MB, shows its progress, can be cancelled and keeps going for a while if Trice is sent to the
background. Search or switch to Continue watching; rename and remove are in the video's actions
menu. Removing a video deletes Trice's copy and progress, and keeps the original file.

Copies are kept out of iCloud and computer backups because they duplicate files you already have.
The list of videos, with titles and progress, is backed up. After a restore, videos without a copy
show "Not on this device": re-import the file to keep its name and progress, or remove it.

`Sources/TriceCore` keeps the copies and an atomically written, versioned catalog:

- An import is copied under a staging name and becomes final only after the catalog is written.
  Launch completes or cleans up imports and removals that were interrupted.
- A catalog that cannot be read is kept as `library-damaged-*.json` and the library is rebuilt
  from its copies, which return as "Recovered video". Unusable entries are dropped the same way,
  and the original catalog is kept before it is rewritten.
- A catalog saved by a newer version of Trice opens read-only: videos play, nothing is written.

## Mac app

- **Window:** the videos are in the sidebar, with search and All Videos or Continue Watching. The
  selected video plays in the rest of the window.
- **Import:** File > Import Videos… (⌘O), the toolbar button, or drop videos on the window. Import
  works as on iPhone: progress and Cancel at the bottom of the sidebar.
- **Player:** AVKit's player. Click the video to use its keyboard controls, such as Space to play or
  pause. Picture in Picture and full screen are in its controls; View > Enter Full Screen shows the
  whole window full screen.
- **Menus:** Controls has Play or Pause and Skip Back or Forward 10 Seconds (⌘← and ⌘→). Video has
  Rename…, Re-import… and Remove from Library… (⌘⌫). While you type in the search or rename field,
  those three keys edit the text instead.
- **Quitting:** ⌘Q, closing the window or logging out saves the position of the video that is
  playing, in the window or in Picture in Picture, and cancels a running import. When macOS restores
  windows, the window comes back with its size, position and selected video.
- **Sandbox:** Trice runs in the App Sandbox with the hardened runtime. It can read only the files
  you pick or drop, and has no network access. A build signed to run locally, without a team, has
  no hardened runtime: Xcode leaves it off for that ad-hoc signature. The library is in the app's
  container, at
  `~/Library/Containers/com.jobloom.trice/Data/Library/Application Support/Trice/` (`library.json`
  and the `Media` folder). Copies are kept out of Time Machine, like iCloud backups on iPhone; the
  list of videos is backed up.

## Player

The native AVKit player provides seeking, playback speed, full screen, AirPlay, available embedded
subtitles and alternate audio, and Picture in Picture on supported devices. Picture in Picture keeps
playing after you leave the player and brings you back to it when restored. Extra buttons skip ten
seconds. Opening a video does not interrupt other audio; Trice takes over when playback starts and
hands back when playback ends. Progress saves every five seconds, when the app leaves the
foreground and when playback ends. Completed videos reopen at the beginning. Codec and track
availability depend on the file and device; external subtitle files are a later step.

## YouTube downloads (personal use only)

Trice can download ordinary public YouTube videos into the library for your own personal viewing.
It is for personal use only and will never be submitted to the App Store: YouTube's terms don't
allow downloading outside YouTube's own features. Respecting those terms and the copyright of each
video is your responsibility. Trice shows this notice before the first download.

Choose **Download from YouTube** in the toolbar (on the Mac also File > Download from YouTube…,
⇧⌘D). Accept the notice once, paste a link and choose Find Video, pick a quality and choose
Download. The download's progress shows below the list with Cancel. A cancelled or failed download
stays there with Resume and Remove until it finishes or is removed. On iPhone and iPad,
**Download over cellular** in the same sheet is off at first, so downloads wait for Wi-Fi.

- Trice never signs in to YouTube and sends no cookies. Like a browser, it uses the anonymous
  visitor ID YouTube issues with its first answer, and keeps it in memory for that run only.
- It refuses, with a plain message:
  - DRM-protected videos (Widevine, FairPlay, PlayReady);
  - purchases, rentals and Premium-only content;
  - private, members-only and age-restricted videos.
- You pick a quality from those your device can play:
  - up to 1080p in H.264 on every device;
  - up to 2160p (4320p where offered), 60 fps and HDR in AV1, on devices with an A17 Pro, M3 or
    later chip.

  Picture and sound are combined into one MP4 without re-encoding.
- Downloads resume after a failure or a cancel; on iPhone and iPad they continue in the
  background.
- A finished download enters the library like an import, with its title and YouTube link.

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
7. Play music in another app and open a video without playing it: the music keeps playing.
   Play the video: the music stops. Go back to the list: the music can resume.
8. Picture in Picture: start it and go back to the list (it keeps playing), restore it (the
   player comes back), close it from the list (Continue watching shows the saved time), and swipe
   home during playback (it starts automatically). On iPad, pick another video while it plays.
9. Play to a known time, force-quit Trice and relaunch: playback resumes within five seconds of
   that time. A finished video reopens at the beginning.
10. Remove the video that is open on iPhone (you return to the list); rename one to an empty name
    (Save stays disabled).
11. iPad: rotation, Split View, Slide Over, Stage Manager and a hardware keyboard.
12. VoiceOver: rows read the title, duration and progress, missing videos say so, and finished
    imports are announced.
13. Once YouTube answers this network (see YouTube downloads above), download a Creative Commons
    video and lock the device for a minute: it keeps downloading and is in the library afterwards.
    Force-quit Trice during a download: after relaunch it is listed with Resume and Remove.
14. With Download over cellular off, start a download on cellular data only: it waits; turn on
    Wi-Fi and it continues.

## Mac checklist before release

The Mac tests do not cover these. Run them from Xcode on a Mac, ideally on both Apple silicon and
Intel.

1. Import with ⌘O and by dropping files from Finder: from your home folder, an external drive and
   iCloud Drive with the file not yet downloaded. Drop a file that is not a video: Trice says so.
2. Click the video, then try its keyboard controls and ⌘← and ⌘→. Type in the search field and in
   Rename: ⌘←, ⌘→ and ⌘⌫ move the caret or delete there, and the video does not skip.
3. Picture in Picture: start it, switch to another app, then restore it; also close it from its
   window. Continue Watching shows the saved time.
4. Full screen: the green window button (or ⌃⌘F) and the player's own full-screen button; leave
   both and keep watching.
5. Play to a known time and press ⌘Q; relaunch: playback resumes at that time. Do the same by
   closing the window, and with a video in Picture in Picture and nothing selected.
6. Turn off System Settings > Desktop & Dock > Close windows when quitting an application, quit and
   relaunch: the window keeps its size, position and selected video.
7. Run `tmutil isexcluded` on the `Media` folder in the container: it is excluded; `library.json`
   is not.
8. VoiceOver: sidebar rows read the title, duration and progress, and finished imports are
   announced.
9. Once YouTube answers this network, download a Creative Commons video from a Release build
   signed with your team: the sandbox lets it connect, and the video plays from the library.

This milestone covers the local-video workflow selected for #1. Transfer/sync and external
subtitle import need separate design and device validation.

Platform references: [AVPlayerViewController](https://developer.apple.com/documentation/avkit/avplayerviewcontroller),
[Files import and security-scoped access](https://developer.apple.com/documentation/swiftui/view/fileimporter(ispresented:allowedcontenttypes:allowsmultipleselection:oncompletion:)),
[excluding files from backups](https://developer.apple.com/documentation/foundation/optimizing-your-app-s-data-for-icloud-backup).
