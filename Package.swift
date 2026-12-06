// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TriceCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "TriceCore", targets: ["TriceCore"])],
    targets: [
        .target(name: "TriceCore"),
        .testTarget(name: "TriceCoreTests", dependencies: ["TriceCore"], resources: [.copy("Fixtures")]),
        // Tries one real video by hand: swift run trice-youtube-check <link>. Never run in CI.
        .executableTarget(name: "trice-youtube-check", dependencies: ["TriceCore"], path: "Tools/trice-youtube-check")
    ]
)
