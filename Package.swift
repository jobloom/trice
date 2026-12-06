// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TriceCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "TriceCore", targets: ["TriceCore"])],
    targets: [
        .target(name: "TriceCore"),
        .testTarget(name: "TriceCoreTests", dependencies: ["TriceCore"], resources: [.copy("Fixtures")])
    ]
)
