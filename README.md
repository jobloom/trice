# Trice

A local-video library and player for iPhone and iPad.

The first milestone is importing files, organizing a private on-device library and resuming
playback with native controls. Development is tracked in [issue #1](https://github.com/jobloom/trice/issues/1).

## Build and test

Open `Trice.xcodeproj` in Xcode 26 or later, choose an iPhone or iPad simulator and run the
**Trice** scheme. For a physical device, choose your development team in Signing & Capabilities.
Requires iOS/iPadOS 17 or later. No server, account, API key or network permission is needed.
The version is set in `Config/Version.xcconfig`; the icon in `App/Assets.xcassets` is a placeholder.

- `swift test` runs the library core's tests (`Sources/TriceCore`) on macOS with Xcode's toolchain.
- The Trice scheme's tests run on a simulator. One generates a real H.264 movie and imports,
  decodes, plays, resumes, renames, re-imports after its copy is lost and removes it; a UI test
  opens and cancels the Files picker. Test runs never open the real library.
- CI runs both with Xcode 26.3 on iPhone and iPad simulators.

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

## Player

The native AVKit player provides seeking, playback speed, full screen, AirPlay, available embedded
subtitles and alternate audio, and Picture in Picture on supported devices. Picture in Picture keeps
playing after you leave the player and brings you back to it when restored. Extra buttons skip ten
seconds. Opening a video does not interrupt other audio; Trice takes over when playback starts and
hands back when playback ends. Progress saves every five seconds, when the app leaves the
foreground and when playback ends. Completed videos reopen at the beginning. Codec and track
availability depend on the file and device; external subtitle files are a later step.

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

This milestone covers the local-video workflow selected for #1. Downloads, transfer/sync and
external subtitle import need separate design and device validation.

Platform references: [AVPlayerViewController](https://developer.apple.com/documentation/avkit/avplayerviewcontroller),
[Files import and security-scoped access](https://developer.apple.com/documentation/swiftui/view/fileimporter(ispresented:allowedcontenttypes:allowsmultipleselection:oncompletion:)),
[excluding files from backups](https://developer.apple.com/documentation/foundation/optimizing-your-app-s-data-for-icloud-backup).
