import Darwin
import Foundation
import Testing
@testable import Trice

/// The Mac app runs in the App Sandbox and keeps its library in its container, where imported
/// copies stay out of Time Machine and the list of videos does not.
@MainActor
@Suite(.serialized)
struct SandboxTests {
    /// The container's own folder, `~/Library/Containers/<bundle id>/Data`, in a sandboxed app.
    private let container = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)

    @Test func testsRunSandboxedWithoutOpeningTheRealLibrary() {
        #expect(ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil)
        #expect(container.path.hasSuffix("/Library/Containers/com.jobloom.trice/Data"))
        #expect(LibraryModel.isHostingUnitTests)
    }

    @Test func theLibraryIsInTheContainersApplicationSupport() throws {
        let library = try LibraryModel.defaultDirectory()
        #expect(library.standardizedFileURL.path
            == container.appendingPathComponent("Library/Application Support/Trice").standardizedFileURL.path)
    }

    @Test func copiesInTheContainerStayOutOfTimeMachine() async throws {
        // Next to the real library, in the same Application Support folder, but never the library itself.
        let root = container.appendingPathComponent("Library/Application Support/TriceTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Clip.mp4")
        try await makeTestMovie(at: source)
        let directory = root.appendingPathComponent("Library")
        let model = LibraryModel(directory: directory)
        await model.load()
        await model.importFiles([source])
        #expect(model.problem == nil)

        let video = try #require(model.videos.first)
        let copy = try #require(model.localURL(for: video))
        let media = copy.deletingLastPathComponent()
        let catalog = directory.appendingPathComponent("library.json")
        for url in [media, copy] {
            #expect(try isExcludedFromBackup(url), "\(url.lastPathComponent) is excluded")
            #expect(hasTimeMachineExclusion(url), "\(url.lastPathComponent) carries Time Machine's exclusion")
        }
        #expect(try !isExcludedFromBackup(catalog))
        #expect(!hasTimeMachineExclusion(catalog))
    }

    private func isExcludedFromBackup(_ url: URL) throws -> Bool {
        try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup ?? false
    }

    /// The attribute Time Machine checks to skip an item; `isExcludedFromBackup` sets it on macOS.
    private func hasTimeMachineExclusion(_ url: URL) -> Bool {
        getxattr(url.path, "com.apple.metadata:com_apple_backup_excludeItem", nil, 0, 0, 0) > 0
    }
}
