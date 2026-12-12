import Foundation
import Testing
import TriceCore
@testable import Trice

/// The downloads bar names the folder a download goes into, for the running download and for one
/// that stopped, and says Unfiled once that folder is gone, as the library then files it there.
@MainActor
@Suite(.serialized)
final class DownloadsBarTests {
    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @Test func theBarNamesTheFolderADownloadGoesInto() async throws {
        let model = LibraryModel(directory: root.appendingPathComponent("Library"))
        await model.load()
        let folder = try #require(try? await model.createFolder(named: "Music videos", kind: .music).get())
        // The app makes its engine when the library opens; one for a library of its own will do here.
        let engine = try DownloadEngine(library: VideoLibrary(directory: root.appendingPathComponent("Engine")),
                                        sessionIdentifier: "tests-" + UUID().uuidString)
        let downloads = DownloadsModel(engine: engine, settings: DownloadSettings(persistent: false),
                                       library: DownloadsLibrary(folderName: { model.folder($0)?.name }),
                                       notices: DownloadNotices(enabled: false), finished: { _ in })

        #expect(downloads.destinationName(of: folder.id) == "“Music videos”")
        #expect(downloads.destinationName(of: nil) == "Unfiled")
        await model.deleteFolder(folder, deletingItems: false)
        #expect(downloads.destinationName(of: folder.id) == "Unfiled")
    }
}
