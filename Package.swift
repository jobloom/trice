// swift-tools-version: 6.0
import Foundation
import PackageDescription

let plugins = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testing: [SwiftSetting] = FileManager.default.fileExists(atPath: plugins + "/libTestingMacros.dylib")
    ? [.unsafeFlags(["-plugin-path", plugins])] : []

let package = Package(
    name: "TriceCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "TriceCore", targets: ["TriceCore"])],
    targets: [
        .target(name: "TriceCore"),
        .testTarget(name: "TriceCoreTests", dependencies: ["TriceCore"], swiftSettings: testing)
    ]
)
