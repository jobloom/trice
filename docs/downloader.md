# YouTube downloader

Status, 2026-12-06: the engine is in `Sources/TriceCore/Download`, and the iPhone, iPad and Mac
apps have screens for it. YouTube answers a first request with its bot check, and Trice now asks
once more with the anonymous visitor ID YouTube issues with it. A full download through the
manual check against the real site is still to be run; see the results below.

Trice downloads ordinary public YouTube videos for personal use only, and will never be submitted
to the App Store: YouTube's terms forbid downloading outside YouTube's own features. Respecting
those terms and each video's copyright is the user's responsibility. Trice shows a notice saying
so before the first download.

## Rules the code enforces

- **DRM is refused.** A video is refused, whatever else YouTube's answer says, if any part of it
  shows DRM: a license server, DRM parameters, a stream naming Widevine, FairPlay or PlayReady, or
  any other field about DRM or licenses that is set, whatever its type. Trice never picks a clear
  stream of a video that is protected anywhere. Purchases, rentals and Premium-only content are
  refused the same way.
- **No account.** Trice has no login. Requests carry no cookies, account or token, and the
  sessions accept and store no cookies.
- **An anonymous visitor ID, as a browser uses.** YouTube answers a request without a visitor ID
  with its bot check and issues an anonymous visitor ID in `responseContext.visitorData`, as it
  does for a browser's first visit.
  - Trice then asks the same client once more with that ID in the `X-Goog-Visitor-Id` header.
  - It keeps the ID in memory and sends it with its later player requests in that run.
  - It is never written to disk, so each launch starts without one.
  - The ID is not a sign-in and goes with no cookies.
- **No gates are opened.** Trice does not pre-confirm content or age warnings
  (`contentCheckOk`/`racyCheckOk`). A video behind a sign-in, an age check, a members-only wall, a
  region block or a content warning is refused with a plain message, and that refusal is final:
  nothing is asked again and no other client is tried. A bot check is final too, once the single
  visitor-ID retry has been made, or at once when YouTube issued no ID. An answer that would play
  but marks the video as not family-safe is refused as age-restricted.
- **Only one fallback.** The second client is asked only when the first refuses a video without
  giving any reason: "Video unavailable", "This video is unavailable on this device" or "The
  following content is not available on this app", and nothing more. This is how YouTube treats
  "made for kids" videos on the visionOS client. Any other wording, including a removal notice, is
  final.
- **The notice comes first.** `DownloadEngine` contacts YouTube only after
  `DownloadNotice.accept()` has been called.

## Getting stream addresses: our own InnerTube client

The engine asks YouTube's player API itself, as one of two YouTube apps:

- `VISIONOS`, YouTube's Apple Vision Pro app.
- `IOS_PRODUCER`, YouTube's iOS creator app. It offers only H.264 and AAC, but it does serve
  made-for-kids videos.

Neither app needs a proof-of-origin token or YouTube's JavaScript player. Their stream addresses
are plain URLs, so Trice never runs YouTube's code and never deciphers a signature or the "n"
parameter. These are the clients yt-dlp falls back to when no JavaScript runtime is available.
The client values (`InnerTube.swift`) are copied from yt-dlp's table in
`yt_dlp/extractor/youtube/_base.py` (release 2026.12.06).

**Why not YouTubeKit.** [YouTubeKit](https://github.com/alexeichhorn/YouTubeKit) 0.4.11 (MIT,
released 2026-11-30) is maintained and works.

- **How it reads streams:** it solves the signature and "n" challenges by running YouTube's
  player JavaScript in JavaScriptCore, using bundled meriyah and astring and yt-dlp's own solver
  script (`yt-dlp/ejs`). Its optional remote fallback lets the author's server run the extraction,
  with the device making the requests.
- **Why it doesn't fit our rules:**
  - When its usual clients return no streams, it automatically tries an age-gate workaround
    (`bypassAgeGate()`, through the `WEB_CREATOR` client).
  - It pre-confirms content warnings.
  - It drops DRM streams silently instead of reporting them.
  - None of this can be switched off without forking it.
- **Why it doesn't fit our tests:** it calls `URLSession.shared` directly, so it can't be tested
  against recorded answers, and its integration tests go to the live network.

Our client is about 1,850 lines with no dependency and no JavaScript, and its tests use fixtures.

**When YouTube changes.** This happens often. On 2026-08-17, for example, YouTube refused every
stream of the `ANDROID_VR` client. Our client fails safe: an answer it doesn't understand, stream
addresses behind a cipher, SABR-only streaming, or addresses refused even after asking again all
end with `DownloadError.extractionChanged`. The user sees "YouTube changed how it delivers videos…
An update to Trice is needed." Nothing is retried in another way. The usual fix is to update the
two client entries from yt-dlp's table.

## Formats and resolutions

AVFoundation reads MP4 but not WebM, so only MP4 streams are offered:

| Stream | Codecs | Offered on |
| --- | --- | --- |
| Picture | H.264 (`avc1`) | every device |
| Picture | AV1 (`av01`) | devices that decode AV1 in hardware: A17 Pro and later, M3 and later |
| Picture | HEVC | handled, though YouTube doesn't offer it to these clients |
| Sound | AAC (`mp4a`) | every device; AC-3 and E-AC-3 are handled too |
| Sound only | AAC (`mp4a`) in MP4, saved as M4A | every device |

VP9 and Opus (WebM) are never offered. AV1 support is read from VideoToolbox at run time.

For most qualities YouTube sends the picture and the sound as separate streams. Trice joins them
with `AVMutableComposition` and a passthrough `AVAssetExportSession` into MP4 (QuickTime when MP4
can't carry them), so nothing is re-encoded.

The user picks one quality from `YouTubeVideo.qualities`. There is one choice per resolution,
frame rate and dynamic range, best first. Each choice pairs:

- the best picture: AV1 before HEVC before H.264 when the device decodes it, then the higher
  bitrate;
- the best sound: AAC from the video's original-language track when it is dubbed.

A single-file stream (360p, itag 18) is offered only when no separate stream covers that
resolution.

What that leaves:

- **Devices without AV1** reach 1080p, at 60 fps when the video has it. These are iPhones before
  the 15 Pro, iPads without an M3, M4 or A17 Pro, and M1, M2 and Intel Macs. YouTube encodes H.264
  only up to 1080p for almost all videos, and VP9's 1440p and 2160p are WebM.
- **Devices with AV1** reach 1440p, 2160p and 4320p, 60 fps and HDR, wherever YouTube has an AV1
  encode. It has one for most high-resolution videos, but not all. These are iPhone 15 Pro and
  later, iPads with an M3, M4 or A17 Pro, and Macs with an M3 or later.

**Sound only.** `YouTubeVideo.audioOnly` is the choice to save only the sound, as an M4A file with
no picture:

- It is YouTube's AAC stream in MP4 (`audio/mp4`, `mp4a`), from the original-language track of a
  dubbed video, else the default track, at the highest bitrate. `DownloadQuality.bestAudio` picks
  it, among AAC streams only.
- For ordinary videos that is itag 140, about 128 kbit/s, so about 1 MB a minute. YouTube's Opus
  sound comes only in WebM, which AVFoundation doesn't read.
- The choice carries a label ("Audio only"), the codec, the bitrate and the size, exact when
  YouTube states it.
- A video without an AAC stream has no sound-only choice (`audioOnly` is nil). Asking for one
  anyway ends with a plain message: "YouTube doesn't offer this video's sound on its own as AAC…"

**Channel and thumbnail.** Every download keeps the video's channel (`author` in YouTube's answer)
as the item's channel, which also stands as its artist, and its thumbnail as the item's artwork.
The thumbnail is the largest JPEG on YouTube's image hosts in `videoDetails.thumbnail`, up to
1280 pixels wide as the answer states it (`YouTubeVideo.thumbnailURL`).

**Loudness.** Each stream with sound states its loudness, `loudnessDb`: how many decibels it is
above YouTube's reference level of -14 LUFS (the "content loudness" of YouTube's Stats for nerds).
A download keeps that of the chosen sound, else of any stream, as `Video.loudness` in LUFS
(`Loudness.fromYouTube`), and Even Loudness plays the item by it.

## API

```swift
let engine = try DownloadEngine(library: library)        // one per library, for the app's life
DownloadNotice.accept()                                  // after the user accepts the notice
let video = try await engine.resolve(link)               // YouTubeVideo: title, author (the channel),
                                                         // duration, sourceURL, thumbnailURL,
                                                         // qualities (best first), audioOnly, formats
var named = video                                        // the title and channel the item is saved
named.title = "Song"; named.author = "Artist"            // with can be changed before downloading
let saved = try await engine.download(named, quality: video.qualities[0], into: folderID) { progress in
    // progress.phase: .waiting(until:) / .downloading / .combining / .importing
    // progress.fraction, receivedBytes, totalBytes
}                                                        // returns the library's Video, in that
                                                         // folder (nil: Unfiled)
let song = try await engine.downloadAudio(video, into: folderID) // the sound alone, as M4A
let stopped = await engine.interruptedDownloads()        // cancelled, failed or cut off by a quit;
                                                         // isAudioOnly for the sound alone
let resumed = try await engine.resume(stopped[0])        // fetches only the missing segments
await engine.discard(stopped[0])
engine.handleBackgroundEvents(completion: handler)       // iOS: from handleEventsForBackgroundURLSession
```

`folderID` is the library folder the item goes into, nil for Unfiled. The item has the video's
channel (`Video.channel`), or the artist set before downloading, and, once its thumbnail arrived,
artwork (`VideoLibrary.artworkURL(for:)`). A sound-only download reports no `.combining` phase.
Cancelling the task that runs `download`, `downloadAudio` or `resume` stops it and keeps what was
downloaded. The engine runs as many downloads as it is given; the app runs one at a time from a
`DownloadQueue` (below).

Around the engine, TriceCore has what the app's screens decide with, each tested on its own:

- `DownloadQueue`: the downloads still to do, in order, with the one running. Entries are added,
  moved up or down or to the front, removed, started one at a time, and put back with the reason
  when one can't start, to wait for Retry while the next runs. It is `Codable`: the app keeps it in
  its preferences with the download that was running, so the queue goes on after a relaunch.
- `MusicTitle`: the song and artist cleaned from a music video's title ("Artist - Song (Official
  Video) [4K]" is "Song" by "Artist"), the channel standing as the artist without " - Topic" or
  "VEVO". Only brackets and trailing parts that describe the upload go.
- `LibraryDuplicates`: the items downloaded from a YouTube video before (`Video.youTubeVideoID`,
  from the source), and the items a file to import is already: the same size, and its name as the
  title or the same beginning, middle and end as the item's copy.
- `YouTubeLink.all(in:)` and `Intake`: every video link in pasted or dropped text, each once, and
  what a drop or a paste brings, sorted into links, files and the rest.
- `SharedLinks`: the video links in what another app shares with Trice's share extension (web
  addresses, and links in text), and the `com.jobloom.trice://download?v=<video ID>` link the
  extension opens the app with, which App/Info.plist declares.

## Screens

The library's toolbar has **Download from YouTube** (on the Mac also File > Download from YouTube…,
⇧⌘D). A YouTube link dropped on the Mac window or a folder, or pasted with ⌘V outside a text
field, on iPad a link dragged from Safari, and on iPhone and iPad a link shared with Trice from
Safari's, YouTube's or another app's Share button open it too, with the link filled in and looked
up. It opens one sheet:

1. Until the notice is accepted, the sheet shows it, with Not Now and I Understand.
2. Then it has a link field and Find Video, which asks YouTube. A refusal shows its plain message in
   the sheet.
3. The video's title, channel and length appear, with its qualities: label, codecs and size, best
   first. The one chosen is the quality chosen last, in the sheet or in Settings, or the best one
   below it when the video doesn't have it (`DownloadQuality.preferred`); at first the best. Video or
   Audio only starts as Settings has it for the kind of folder (`DownloadDefaults`): at first Audio
   only for a Music folder. A video the library has already says "Already in ⟨folder⟩" with
   Show, and Download becomes Download Again; one downloading or waiting says so too.
   - **Title** and **Artist** say what the item is saved with. For music, the sound alone or a
     Music folder, they start cleaned (`MusicTitle`), with "Use YouTube's" to put YouTube's back;
     what the person typed is kept when the choice changes.
   - Several links in the field list the videos instead, and Download queues them all, each in the
     quality chosen last (or the best one below it) or as the sound alone with a cleaned title, leaving out those
     already in the library or the downloads.
4. **Save to** offers Unfiled and the library's folders, starting with the folder on screen. A
   YouTube link on the clipboard is filled in when the sheet opens, if macOS lets Trice read the
   clipboard without asking (always before macOS 15.4, afterwards once Trice is allowed in System
   Settings); otherwise the Paste button next to the link fills it in without a prompt.
5. Download closes the sheet and queues the download. One runs at a time: its phase, folder and
   progress show below the list, with Cancel, and the others wait below it, each with Move Up,
   Move Down and Remove, and Download Next in its menu. The Dock icon counts them.

Cancel stops the running download, keeps what it downloaded and starts the next. A stopped
download stays below the list with Resume, which puts it next in line, and Remove. Its folder is
kept in its record (`job.json`), so a download that resumes after Trice was relaunched still lands
there, or in Unfiled if that folder was deleted meanwhile. The queue is kept with the download that
was running when Trice quit: after a relaunch that one resumes from its record, or starts again if
it had none, and the others follow.

Failures never come as an alert. A download that can't start (YouTube refuses the video, or there
isn't room) stays in its place in the queue with the reason and Retry, while the others go on; one
that stops after starting says why next to Resume. While the library isn't in front, a finished or
stopped download posts a notification, and opening it shows the item; permission is asked at the
first download. On iPhone and iPad the sheet, and Settings, also have **Download over cellular**:
off at first, kept in the app's preferences, and applied to segments started or resumed after a
change.

- **App side:** `App/DownloadsModel.swift` (the queue and the sheet's state),
  `App/DownloadViews.swift` and `App/DownloadNotices.swift` (notifications and the Dock count) are
  shared by both apps.
- **At launch:** the library model creates the engine as it opens the library.
- **On iOS:** `handleEventsForBackgroundURLSession` reaches the engine through the app delegate,
  which owns the library, so transfers that finished while Trice was not running are filed.
- **Mac sandbox:** the Mac app has the outgoing-network entitlement for this.

## How a download runs

1. **Free space.** Before writing anything, the engine checks for room for the rest of the
   download, plus a second copy, plus 200 MB. The second copy is needed because joining and
   combining each write the file again before the first copy is deleted.
2. **The record.** `Downloads/<id>/job.json` keeps what the download needs after a relaunch:
   - the video, and whether it saves the video or the sound alone;
   - the chosen streams and their sizes;
   - the folder, the channel, the thumbnail's address and the loudness YouTube states.

   It is version 2. Version 1 records, from before sound-only downloads, still resume, as videos;
   an older Trice leaves a version 2 record alone.
3. **Thumbnail.** Before the streams, the engine fetches the thumbnail into
   `Downloads/<id>/thumbnail.jpg`, unless it is there already.
   - It uses the same session without cookies, only over HTTPS and only to YouTube's image hosts
     (`ytimg.com`, `ggpht.com`), redirects included.
   - Only a JPEG of up to 5 MB is kept, and the wait is short.
   - It is tried once each time the download runs, best effort: a thumbnail that can't be fetched
     never fails the download. A thumbnail fetched before a relaunch is kept.
4. **Preroll wait.** If YouTube's answer has a preroll ad, the engine waits for that time first.
   YouTube refuses the streams until it has passed.
5. **Segments.** Each stream is fetched in 10 MB HTTP range requests, the size yt-dlp also uses.
   Each segment is a download task, saved as its own file in `Downloads/<id>/`, named by its byte
   range, after checking the status, the range and total length in `Content-Range`, and the size.
   `Downloads/` sits next to `Media/` and is kept out of backups.
   - **On iOS** a background `URLSession` gets every segment up front, so the transfer continues
     while Trice is suspended. Segments that finish while Trice isn't running are filed when the
     system wakes it, because each task's description names its download and byte range. At
     launch the engine adopts the tasks still running and cancels those of discarded downloads.
   - **Elsewhere** a few segments run at a time.
6. **Errors.**
   - Expired addresses (HTTP 403 or 410) are asked for again.
   - Network and server errors are retried three times. The count starts again whenever segments
     arrive.
   - A stream whose length changed on YouTube stops the download, as its parts no longer fit.
7. **Finishing.**
   - Segments are joined into one file per stream, and picture and sound are combined. The sound
     alone is not combined: its stream is kept as `output.m4a`.
   - YouTube's separate streams are fragmented MP4 files: every sample is in a fragment, yet
     their `moov` still states the whole length in `mvhd` and in each track's `tkhd` and `mdhd`.
     AVFoundation adds that to the fragments' own length, so a 150-second stream reads as
     300 seconds. The first full download by hand found this.
   - So before combining, or before the sound alone is kept, those duration fields are set to
     zero in place (`FragmentedMP4`):
     - They have a fixed width, 32 or 64 bits, so nothing is resized.
     - A bounds-checked walk over `moov`, `trak` and `mdia` reads the whole structure first.
     - A file that doesn't read cleanly is left as it is and reported, and an ordinary,
       unfragmented movie is never touched.
   - A finished file more than a second longer than YouTube states (`lengthSeconds` or the
     streams' `approxDurationMs`) is not added: "The combined file is longer than the video."
   - The file must play on this device, and have a picture, or sound for the sound alone.
   - It then goes through the library's import pipeline: staged in `Media/`, committed to the
     catalog with its title, watch page (`Video.sourceURL`), channel (`Video.channel`), loudness
     (`Video.loudness`) and the length read from the file, and kept out of backups. The thumbnail becomes the item's
     artwork, `Artwork/<id>.jpg` next to `Media/`, also out of backups.
   - A download interrupted after the commit is recognised as done.
   - An item whose thumbnail couldn't be fetched has no artwork; the app can make a picture from
     the file.

## Tests

`swift test` covers this with fixtures and generated media. Nothing in the tests or in CI goes
to the network.

- **Fixtures.** `Tests/TriceCoreTests/Fixtures/YouTube` holds player answers for:
  - an ordinary 4K video, with YouTube's usual list of thumbnails;
  - an HDR 60 fps video with a dubbed track;
  - a made-for-kids video, as both clients see it;
  - DRM, payment, Premium, private, age, region, members-only, removed, live, content-warning,
    cipher-only and SABR-only answers.

  `player-bot-check.json` is the answer YouTube sent this project on 2026-12-06, with its
  identifiers replaced. The others follow the same answer shape with invented videos.
- **Coverage:**
  - link parsing, every link in pasted text, what a drop or a paste brings, and the links another
    app shares, as the share extension receives them and as it hands them to the app;
  - the queue: order, one at a time, reordering, removing, Retry and keeping it between launches;
  - cleaned music titles, and the duplicates of a download or an import;
  - answer reading and every refusal;
  - quality selection with and without AV1, and the sound-only choice with and without AAC;
  - the choice of thumbnail, and that thumbnails come only from YouTube's image hosts over HTTPS;
  - segment planning and task descriptions;
  - the title and source hook in the import pipeline;
  - combining fragmented H.264 and AAC streams generated on the test machine;
  - the whole engine against a stub YouTube. That includes the notice, the space check, resuming
    after a failure with range requests for only the missing segments, cancel and discard,
    expired addresses, a single-file download after a preroll wait, and cleaning up leftovers;
  - the sound alone: saved as M4A at its real length despite its stated one, with its title,
    channel and artwork, in its folder, also when it resumes after a relaunch; a video without
    AAC offers no such choice;
  - a thumbnail that can't be fetched, which never fails a download, and a version 1 record, which
    still resumes as a video;
  - the visitor ID:
    - a bot check that issues one is asked once more with it, and the answer plays;
    - a second bot check, or one without an ID, is final;
    - the ID goes with later player requests of the same run but not to the streams, and a new run
      starts without one;
    - no other refusal is asked again.

**UI tests.** The iPhone, iPad and Mac UI tests accept the notice, paste a link, pick 360p,
see the progress and find the video in the library; the Mac's also paste three links with ⌘V and
see them download one after another. On iPhone and iPad, a link shared to Trice's share extension,
from Trice's own share sheet as Safari and YouTube aren't at hand, opens the sheet looked up. They launch the app with `TRICE_UI_TEST_YOUTUBE=1`. The
Mac app's unit tests download through the same stand-in: a queue reordered, cancelled, resumed and
opened again, a refused video waiting for Retry, a music video saved with its cleaned title, and a
video downloaded before.

- In debug builds only, that makes the app create the engine with
  `DownloadEngine(library:routingRequestsThrough:noticeAccepted:)`, so every request goes to
  `App/UITestYouTube.swift` instead of the network.
- That stand-in answers the player API for any invented video ID, among them a music video named
  as YouTube names them and a video its uploader removed, and serves picture and sound generated at
  launch.
- The notice's acceptance stays in memory, so each run starts like a first launch.
- Release builds contain neither.

**Manual check.** To try one real video by hand, run:

```sh
swift run trice-youtube-check 'https://www.youtube.com/watch?v=SkVqJ1SGeL0' [--quality 1080p] [--keep]
```

It downloads into a temporary library, prints the tracks and length of the result and deletes it.
Use it only with videos you may download, such as Creative Commons videos.

**Results on 2026-12-06.** All on "Caminandes 3: Llamigos", a Creative Commons Attribution video on
the Blender channel.

- **First manual check.** It ran before the visitor-ID retry existed. YouTube answered the
  `VISIONOS` player request with `LOGIN_REQUIRED`: "Sign in to confirm you're not a bot", and the
  engine stopped with its bot-check message.
- **Checked by hand afterwards.** That answer carried an anonymous visitor ID, and the same request
  with it in `X-Goog-Visitor-Id` was answered `OK`, with plain stream addresses:
  - no `signatureCipher`, `n` or `pot`;
  - H.264 itags 137 (1080p), 136 and 134, AV1 itag 399 (1080p) and AAC itag 140;
  - an `expiresInSeconds`.

  A ranged request for itag 134 returned `206` with MP4 bytes. This is the retry Trice now makes.
- **First full download by hand,** with `trice-youtube-check … --quality 360p`. It resolved through
  the visitor-ID retry and offered 1080p to 144p in AV1 with AAC. It downloaded 6.7 MB in 2.1 s,
  then combined and added the video, which plays.
- **What it found:** the saved length was 300.1 s for a 150.04 s video, because of the stated
  durations described under Finishing. That is now repaired, and the length guard was added.
- **Still to do:** run the same check again on the repaired build.
