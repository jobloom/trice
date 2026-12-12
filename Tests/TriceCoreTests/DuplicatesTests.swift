import Foundation
import Testing
@testable import TriceCore

/// No accidental duplicates (#9, P1-5): the library finds a YouTube video downloaded before, and a
/// file imported before, by its name and size or, renamed since, by its content.
@Suite final class DuplicatesTests {
    private let temporary: URL

    init() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: temporary) }

    private func file(_ name: String, _ bytes: [UInt8]) throws -> URL {
        let url = temporary.appendingPathComponent(name)
        try Data(bytes).write(to: url)
        return url
    }

    @Test func aDownloadIsFoundByItsYouTubeVideo() async throws {
        let library = try VideoLibrary(directory: temporary.appendingPathComponent("Library"))
        let staged = try await library.stageImport(from: try file("a.mp4", [1, 2, 3]), title: "Llamas",
                                                   sourceURL: URL(string: "https://www.youtube.com/watch?v=Fx7_q2Lr9aZ"))
        let downloaded = try await library.commitImport(staged, duration: 10)
        let imported = try await library.importVideo(from: try file("b.mp4", [4, 5]), duration: 10)
        let videos = await library.allVideos()

        #expect(downloaded.youTubeVideoID == "Fx7_q2Lr9aZ")
        #expect(imported.youTubeVideoID == nil)
        #expect(LibraryDuplicates.downloads(of: "Fx7_q2Lr9aZ", in: videos).map(\.id) == [downloaded.id])
        #expect(LibraryDuplicates.downloads(of: "SkVqJ1SGeL0", in: videos).isEmpty)
    }

    @Test func aFileIsFoundByItsNameAndSizeOrItsContent() async throws {
        let library = try VideoLibrary(directory: temporary.appendingPathComponent("Library"))
        let bytes = (0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }
        let original = try file("Holiday.mp4", bytes)
        let video = try await library.importVideo(from: original, duration: 10)
        let copy: (Video) -> URL? = { library.mediaURL(for: $0) }

        // The same file again, by name and size: the name is compared ignoring case.
        #expect(LibraryDuplicates.imports(of: original, in: [video], copy: copy).map(\.id) == [video.id])
        let renamedFile = try file("HOLIDAY.mp4", bytes)
        #expect(LibraryDuplicates.imports(of: renamedFile, in: [video], copy: copy).map(\.id) == [video.id])

        // Renamed in Trice since, it is still the same file: its content says so.
        try await library.rename(video.id, to: "Summer in Lisbon")
        let renamed = try #require(await library.allVideos().first)
        #expect(LibraryDuplicates.imports(of: original, in: [renamed], copy: copy).map(\.id) == [renamed.id])

        // A different file of the same size is not, whatever its name; nor is one of another size.
        var other = bytes
        other[150_000] ^= 0xFF
        #expect(LibraryDuplicates.imports(of: try file("Another.mp4", other), in: [renamed], copy: copy).isEmpty)
        #expect(LibraryDuplicates.imports(of: try file("Holiday 2.mp4", Array(bytes.dropLast())), in: [renamed],
                                          copy: copy).isEmpty)

        // Without its copy on this device, only the name can tell.
        #expect(LibraryDuplicates.imports(of: original, in: [renamed], copy: { _ in nil }).isEmpty)
        #expect(LibraryDuplicates.imports(of: original, in: [video], copy: { _ in nil }).map(\.id) == [video.id])
    }

    @Test func smallFilesAreComparedWhole() throws {
        let one = try file("one.m4a", [1, 2, 3, 4, 5])
        let two = try file("two.m4a", [1, 2, 3, 4, 5])
        let three = try file("three.m4a", [1, 2, 3, 4, 6])
        #expect(LibraryDuplicates.sameContent(one, two, size: 5))
        #expect(!LibraryDuplicates.sameContent(one, three, size: 5))
    }
}
