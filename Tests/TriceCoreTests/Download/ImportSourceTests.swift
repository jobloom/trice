import Foundation
import Testing
@testable import TriceCore

/// The import pipeline's hook for downloads: a title and a source link travel with a staged copy.
@Suite final class ImportSourceTests {
    private let temporary: URL
    private let source = URL(string: "https://www.youtube.com/watch?v=SkVqJ1SGeL0")!

    init() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: temporary) }

    private func file(_ name: String) throws -> URL {
        let url = temporary.appendingPathComponent(name)
        try Data([1, 2, 3, 4]).write(to: url)
        return url
    }

    @Test func titleAndSourceAreKeptAndSurviveReopenAndReimport() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let staged = try await library.stageImport(from: file("output.mp4"), title: "  Caminandes 3: Llamigos  ",
                                                   sourceURL: source)
        #expect(staged.title == "Caminandes 3: Llamigos")
        let downloaded = try await library.commitImport(staged, duration: 150)
        #expect(downloaded.sourceURL == source)
        let imported = try await library.importVideo(from: file("Holiday.mov"), duration: 10)
        #expect(imported.sourceURL == nil && imported.title == "Holiday")

        let reopened = try VideoLibrary(directory: directory)
        #expect(reopened.health == LibraryHealth())
        let saved = await reopened.allVideos()
        #expect(saved.first { $0.id == downloaded.id }?.sourceURL == source)
        #expect(saved.first { $0.id == downloaded.id }?.title == "Caminandes 3: Llamigos")
        #expect(saved.first { $0.id == imported.id }?.sourceURL == nil)

        // Re-importing a file for a downloaded video keeps where it came from.
        let again = try await reopened.stageImport(from: file("copy.mp4"))
        let replaced = try await reopened.commitImport(again, duration: 150, replacing: downloaded.id)
        #expect(replaced.sourceURL == source && replaced.title == "Caminandes 3: Llamigos")
    }

    @Test func catalogsWithoutSourcesOpenAndSourcesThatAreNotWebLinksAreDropped() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let video = try await library.importVideo(from: file("Clip.mp4"), duration: 20)
        let catalog = directory.appendingPathComponent("library.json")
        let text = try String(contentsOf: catalog, encoding: .utf8)
        #expect(!text.contains("sourceURL"))

        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: catalog)) as? [String: Any])
        var entries = try #require(object["videos"] as? [[String: Any]])
        entries[0]["sourceURL"] = "file:///private/etc/hosts"
        object["videos"] = entries
        try JSONSerialization.data(withJSONObject: object).write(to: catalog)
        let reopened = try VideoLibrary(directory: directory)
        #expect(reopened.health.repairedEntries == 1)
        let saved = await reopened.allVideos()
        #expect(saved.map(\.id) == [video.id])
        #expect(saved.first?.sourceURL == nil)
    }
}
