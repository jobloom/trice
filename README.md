# Trice

A local-video library and player for iPhone, iPad and Mac.

The first milestone is importing files, organizing a private on-device library and resuming
playback with native controls. Development is tracked in [issue #1](https://github.com/jobloom/trice/issues/1).

Open `Trice.xcodeproj` in Xcode 16 or later, choose an iPhone/iPad simulator and run the Trice
scheme. For a physical device, choose your development team in Signing & Capabilities.
Requires iOS/iPadOS 17 or later. No server, account, API key or network permission is needed.

For a native Mac app (macOS 14 or later), choose the **TriceMac** scheme. You can also build
`build/Trice.app` with `Scripts/build-mac.sh` using Swift 6 or later (Command Line Tools work
for the Mac build). It signs the local app
ad hoc and does not install it. Libraries stay on each device; automatic sync is a later step.

Import MP4, MOV or M4V videos through Files on iPhone/iPad, or the native open panel on Mac.
Trice validates playback with AVFoundation, copies
each file into Application Support and shows its thumbnail, duration and size. Search or
switch to Continue watching; rename and remove are available in the video's actions menu.
Removing a video deletes Trice's copy and progress, and keeps the original file.

The native AVKit player provides seeking, full screen, AirPlay, available embedded subtitles
and alternate audio, and Picture in Picture on supported devices. Additional controls offer
10-second skips and 0.5–2× speed. Progress saves every five seconds, when the app leaves the
foreground and when the player closes. Completed videos reopen at the beginning. Codec and
track availability depend on the file and device; external subtitle files are a later step.

`Sources/TriceCore` owns local copies and an atomically written versioned catalog. It rejects
corrupt catalogs rather than replacing them. Import/delete roll back their file changes if
the catalog cannot be written. `swift test` runs its persistence and recovery tests on macOS;
CI also builds the app, exercises Files import/cancel and generates a real H.264 movie to test
import, decoded frames, player readiness, exact seek, saved resume and unsupported-file
rejection on iPhone and iPad simulators.
The same real-media test runs against the native Mac target on Apple Silicon and Intel CI.
Mac builds use AppKit's AVPlayerView, with native Space/JKL and frame-step controls, full
screen and PiP. Use ⌘O to import and ⌘←/⌘→ to skip ten seconds. Normal Mac quit waits for the
active playback checkpoint to finish saving. CI packages a native app for each Mac runner.

Before release, test a long video, 4K media, low storage, an unsupported codec, interrupted
playback, background/PiP, embedded subtitles/audio tracks, and quit/relaunch resume on real
devices. No device or simulator results are implied by the core tests.

This milestone covers the local-video workflow selected for #1. Downloads, transfer/sync and
external subtitle import need separate design and device validation.

Platform references: [AVPlayerViewController](https://developer.apple.com/documentation/avkit/avplayerviewcontroller),
[Files import and security-scoped access](https://developer.apple.com/documentation/swiftui/view/fileimporter(ispresented:allowedcontenttypes:allowsmultipleselection:oncompletion:)).
