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
    /// The app the tests run in: Trice itself in Xcode; with `make test`, a test host of its own,
    /// com.jobloom.trice.tests, so that they stay out of the container that holds your library.
    private let host = Bundle.main.bundleIdentifier ?? ""

    @Test func testsRunSandboxedWithoutOpeningTheRealLibrary() {
        #expect(ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil)
        #expect(["com.jobloom.trice", "com.jobloom.trice.tests"].contains(host), "hosted by \(host)")
        #expect(container.path.hasSuffix("/Library/Containers/\(host)/Data"))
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
        #expect(model.problem == nil && model.backgroundProblem == nil)

        let video = try #require(model.videos.first)
        let copy = try #require(model.localURL(for: video))
        let media = copy.deletingLastPathComponent()
        let catalog = directory.appendingPathComponent("library.json")
        // TriceCore sets `isExcludedFromBackup`, which on macOS writes Time Machine's sticky
        // exclusion. The attribute is checked directly; see `isExcludedFromBackup(_:)`.
        #expect(timeMachineExclusion(of: media) == "com.apple.backupd")
        #expect(timeMachineExclusion(of: copy) == "com.apple.backupd")
        #expect(timeMachineExclusion(of: catalog) == nil)
    }
}
