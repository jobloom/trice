// swift-tools-version: 6.0
import Foundation
import PackageDescription

let plugins = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testing: [SwiftSetting] = FileManager.default.fileExists(atPath: plugins + "/libTestingMacros.dylib")
    ? [.unsafeFlags(["-plugin-path", plugins])] : []

let package = Package(
    name: "TriceCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "TriceCore", targets: ["TriceCore"]),
        .executable(name: "TriceMac", targets: ["TriceDesktop"])
    ],
    targets: [
        .target(name: "TriceCore"),
        .executableTarget(name: "TriceDesktop", dependencies: ["TriceCore"], path: "App",
                          exclude: ["Info.plist", "MacInfo.plist"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "TriceCoreTests", dependencies: ["TriceCore"], swiftSettings: testing)
    ]
)
