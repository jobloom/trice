// swift-tools-version: 6.0
import PackageDescription

// Trice for Mac, built with SwiftPM and the Command Line Tools, without Xcode: `make app`,
// `make test` and `make install` (Makefile, Scripts/). Xcode builds the same app and tests from
// Trice.xcodeproj; the iPhone and iPad app is Xcode's only.
//
// - Trice: the app, from the files Xcode's TriceMac target compiles: the Mac ones in Mac/ and the
//   ones it shares with the iPhone app in App/. Sources/Trice links to both folders.
// - TriceMacTests: the TriceMac scheme's unit tests. Tests/TriceMacTests links to their folders.
// - TriceTestHost: runs those tests inside a sandboxed app, as Xcode runs them inside Trice
//   (Tests/TriceMacTests/Host/HostedTests.swift, Scripts/test.sh).
//
// `make check` keeps the file lists here the same as the Xcode targets'.
let package = Package(
    name: "TriceMac",
    platforms: [.macOS(.v14)],
    // TriceCore, the library at the root of the repository, which Xcode builds too.
    dependencies: [.package(name: "TriceCore", path: "..")],
    targets: [
        .executableTarget(
            name: "Trice",
            dependencies: [.product(name: "TriceCore", package: "TriceCore")],
            exclude: [
                // The iPhone and iPad app's own files.
                "App/TriceApp.swift", "App/LibraryView.swift", "App/PlayerScreen.swift", "App/Info.plist",
                // Scripts/package-app.sh puts these in the app: the icon from the asset catalog, which
                // only Xcode compiles, the privacy manifest, the entitlements and the document types.
                "App/Assets.xcassets", "App/PrivacyInfo.xcprivacy", "Mac/Trice.entitlements", "Mac/Info.plist",
            ],
            sources: [
                "Mac/TriceMacApp.swift", "Mac/MacLibraryView.swift", "Mac/MacPlayerView.swift",
                "Mac/LibraryCommands.swift", "Mac/TextEditingKeys.swift", "Mac/ImportPanel.swift",
                "Mac/MiniPlayer.swift", "Mac/DockMenu.swift", "Mac/SendToDevice.swift",
                "App/LibraryModel.swift", "App/Playback.swift", "App/LibraryParts.swift",
                "App/DownloadsModel.swift", "App/DownloadViews.swift", "App/DownloadNotices.swift",
                "App/LibraryIntake.swift", "App/UITestYouTube.swift",
                "App/TestMovie.swift", "App/SampleVideos.swift", "App/FolderViews.swift",
                "App/NowPlaying.swift", "App/PlayerViews.swift", "App/LibraryUndo.swift", "App/InfoSheet.swift",
                "App/PlaylistViews.swift", "App/ItemGrid.swift", "App/SettingsView.swift",
                "App/LibraryTransfer.swift",
            ],
            // As in the Xcode project.
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "TriceMacTests",
            dependencies: ["Trice", .product(name: "TriceCore", package: "TriceCore")],
            sources: [
                "TriceMacTests/QuitCheckpointTests.swift", "TriceMacTests/TextEditingKeysTests.swift",
                "TriceMacTests/SandboxTests.swift", "TriceMacTests/MenuBarTests.swift",
                "TriceMacTests/PlaybackFlowTests.swift", "TriceMacTests/DownloadsBarTests.swift",
                "TriceMacTests/LibraryChangesTests.swift", "TriceMacTests/PlaybackTurnsTests.swift",
                "TriceMacTests/DownloadQueueFlowTests.swift", "TriceMacTests/ImportQueueTests.swift",
                "TriceMacTests/PlaylistFlowTests.swift", "TriceMacTests/SettingsTests.swift",
                "TriceMacTests/DockMenuTests.swift",
                "TriceAppTests/MediaImportTests.swift", "TriceAppTests/BackupExclusion.swift",
                "TriceAppTests/SubtitlePlaybackTests.swift", "TriceAppTests/TransferRoundTripTests.swift",
                "TriceAppTests/RowTextTests.swift",
                "Host/HostedTests.swift",
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "TriceTestHost",
            // Scripts/test.sh copies the libraries the tests link with @rpath, Swift Testing among them,
            // into the host's Frameworks folder.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
    ]
)
