import AppKit
import Foundation
import SwiftUI
import Testing
import TriceCore
@testable import Trice

/// Imports of #9's Downloads and import stream:
/// - P1-7: a second import waits for the first instead of bouncing, and a drop or a paste imports
///   its files and hands its YouTube links to the download sheet;
/// - P1-5: a file the library has already is asked about before it is imported again;
/// - P1-8: files that fail are listed in a banner below the list, with Retry, never in an alert.
@MainActor
@Suite(.serialized)
final class ImportQueueTests {
    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    private func library() async -> LibraryModel {
        let model = LibraryModel(directory: root.appendingPathComponent("Library"))
        await model.load()
        return model
    }

    /// A short movie named `name`; `seconds` gives it its own size.
    private func movie(_ name: String, seconds: Double = 2) async throws -> URL {
        let url = root.appendingPathComponent(name)
        try await makeTestMovie(at: url, seconds: seconds)
        return url
    }

    @Test func aSecondImportWaitsForTheFirstInsteadOfBouncing() async throws {
        let model = await library()
        let (one, two, three) = (try await movie("One.mp4", seconds: 1), try await movie("Two.mp4", seconds: 2),
                                 try await movie("Three.mp4", seconds: 3))
        model.enqueueImport(ImportRequest(urls: [one, two], folderID: nil))
        model.enqueueImport(ImportRequest(urls: [three], folderID: nil))
        #expect(model.importQueue.count == 2)
        #expect(model.waitingImportFiles == 1, "the import bar says one more file waits")
        // A file that waits already isn't added twice.
        model.startImport([three])
        try await until("all three are imported") { model.videos.count == 3 && model.importing == nil }
        #expect(Set(model.videos.map(\.title)) == ["One", "Two", "Three"])
        #expect(model.problem == nil && model.backgroundProblem == nil)
        #expect(model.importQueue.isEmpty)
    }

    @Test func importingAFileAgainAsksFirst() async throws {
        let model = await library()
        let films = try #require(try? await model.createFolder(named: "Films", kind: .video).get())
        let holiday = try await movie("Holiday.mp4", seconds: 1)
        await model.importFiles([holiday], into: films.id)
        let item = try #require(model.videos.first)

        // The same file: asked first, and Cancel imports nothing.
        model.startImport([holiday])
        try await until("it asks") { model.duplicateImport != nil }
        let again = try #require(model.duplicateImport)
        #expect(again.matches.map(\.video.id) == [item.id] && again.others.isEmpty)
        #expect(again.title == "“Holiday.mp4” is already in “Films”")
        model.resolve(again, nil)
        #expect(model.duplicateImport == nil)

        // Renamed in Trice since, it is still found; with a new file, Skip imports only that one.
        _ = await model.editDetails(of: item, title: "Lisbon", artist: "", folderID: films.id)
        let beach = try await movie("Beach.mp4", seconds: 2)
        model.startImport([holiday, beach])
        try await until("it asks about one of two") { model.duplicateImport != nil }
        let some = try #require(model.duplicateImport)
        #expect(some.title == "1 of these 2 files is already in your library")
        #expect(some.others == [beach])
        model.resolve(some, .skip)
        try await until("the new one is imported") { model.videos.count == 2 && model.importing == nil }

        // Import Again brings a second copy.
        model.startImport([holiday])
        try await until("it asks again") { model.duplicateImport != nil }
        model.resolve(try #require(model.duplicateImport), .importAll)
        try await until("the second copy is imported") { model.videos.count == 3 && model.importing == nil }
        #expect(model.problem == nil)
    }

    @Test func filesThatFailAreListedInABannerWithRetryNotInAnAlert() async throws {
        let model = await library()
        let later = root.appendingPathComponent("Later.mp4")
        let notes = root.appendingPathComponent("Notes.txt")
        try Data("not a video".utf8).write(to: notes)
        await model.importFiles([later, notes])

        let problem = try #require(model.backgroundProblem)
        #expect(model.problem == nil, "no alert over what plays")
        #expect(problem.message == "2 of 2 files couldn't be imported.")
        #expect(problem.details.count == 2 && problem.details[1].hasPrefix("Notes.txt: Trice can import"))
        // Retry is for the file that may import another time; a text file never will.
        let retry = try #require(problem.retry)
        try await makeTestMovie(at: later)
        retry()
        #expect(model.backgroundProblem == nil)
        try await until("the file is imported") { model.videos.count == 1 && model.importing == nil }
        #expect(model.videos.first?.title == "Later")
        #expect(model.backgroundProblem == nil)

        // One file that can't be imported says why in one line, without Retry.
        await model.importFiles([notes])
        let one = try #require(model.backgroundProblem)
        #expect(one.message.hasPrefix("“Notes.txt” couldn't be imported. Trice can import"))
        #expect(one.retry == nil && one.details.isEmpty)
    }

    @Test func aDropOrAPasteImportsItsFilesAndHandsItsLinksToTheDownloadSheet() async throws {
        let model = await library()
        let file = try await movie("Dropped.mp4")
        let link = try #require(URL(string: "https://www.youtube.com/watch?v=SkVqJ1SGeL0"))

        // Without downloads, links can't be downloaded, and the alert says so.
        var handed: [YouTubeLink] = []
        #expect(model.add(Intake(urls: [file, link]), into: nil) { handed = $0 })
        #expect(handed.isEmpty && model.problem == "YouTube downloads are unavailable right now.")
        model.problem = nil
        try await until("the file is imported") { model.videos.count == 1 && model.importing == nil }

        // With them, the links open the download sheet.
        let library = try #require(model.openLibrary)
        model.downloads = DownloadsModel(engine: try DownloadEngine(library: library, sessionIdentifier: "tests-" + UUID().uuidString),
                                         settings: DownloadSettings(persistent: false),
                                         library: model.downloadsLibrary, notices: DownloadNotices(enabled: false),
                                         finished: { _ in })
        #expect(model.add(Intake(texts: ["Watch https://youtu.be/SkVqJ1SGeL0 and https://youtu.be/Fx7_q2Lr9aZ"]), into: nil) {
            handed = $0
        })
        #expect(handed.map(\.videoID) == ["SkVqJ1SGeL0", "Fx7_q2Lr9aZ"])
        #expect(model.problem == nil)

        // Something Trice can't add says what it can.
        #expect(!model.add(Intake(texts: ["just some words"]), into: nil) { _ in })
        #expect(model.problem?.hasPrefix("Trice adds video and music files, and links to YouTube videos.") == true)
    }

    /// Edit > Paste (⌘V) reaches the window's paste handler from the list, as the library window's
    /// does; with a text field being edited, such as the search field, it pastes into the field as
    /// everywhere else, and the handler never sees it.
    @Test func aPasteInATextFieldStaysInTheField() async throws {
        let pastes = PasteCounter()
        let host = NSHostingView(rootView: PasteTestView(pastes: pastes))
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 420, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await until("the view is laid out") { Self.find(NSTextField.self, in: host) != nil
            && Self.find(NSTableView.self, in: host) != nil }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(" world", forType: .string)

        let field = try #require(Self.find(NSTextField.self, in: host))
        try #require(window.makeFirstResponder(field))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.setSelectedRange(NSRange(location: 5, length: 0))
        #expect(editor.tryToPerform(#selector(NSText.paste(_:)), with: nil))
        #expect(editor.string == "hello world")
        try await Task.sleep(for: .milliseconds(200))
        #expect(pastes.count == 0, "the field took it")

        let table = try #require(Self.find(NSTableView.self, in: host))
        try #require(window.makeFirstResponder(table))
        try await Task.sleep(for: .milliseconds(200))
        #expect(table.tryToPerform(#selector(NSText.paste(_:)), with: nil))
        try await until("the window's handler got it") { pastes.count == 1 }
    }

    private static func find<View: NSView>(_ type: View.Type, in view: NSView) -> View? {
        if let found = view as? View { return found }
        for subview in view.subviews {
            if let found = find(type, in: subview) { return found }
        }
        return nil
    }

    @Test func anItemIsShownInItsList() async throws {
        let model = await library()
        let films = try #require(try? await model.createFolder(named: "Films", kind: .video).get())
        await model.importFiles([try await movie("In folder.mp4", seconds: 1)], into: films.id)
        await model.importFiles([try await movie("Unfiled.mp4", seconds: 2)])
        let filed = try #require(model.videos.first { $0.title == "In folder" })
        let unfiled = try #require(model.videos.first { $0.title == "Unfiled" })
        #expect(model.scope(showing: filed.id) == .folder(films.id))
        #expect(model.scope(showing: unfiled.id) == .unfiled)
        model.reveal(filed.id)
        #expect(model.revealRequest == filed.id)
    }

    private func until(_ what: Comment, within seconds: Double = 30, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            try #require(Date() < deadline, what)
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}

/// Counts what reaches a paste handler.
@MainActor
private final class PasteCounter {
    var count = 0
}

/// A text field and a list under one paste handler, as the library window has them.
private struct PasteTestView: View {
    let pastes: PasteCounter
    @ViewState private var text = "hello"
    @ViewState private var selection: Int?

    var body: some View {
        VStack {
            TextField("Search", text: $text)
            List(selection: $selection) {
                Text("One").tag(1)
                Text("Two").tag(2)
            }
        }
        .onPasteCommand(of: [.fileURL, .url, .plainText]) { _ in pastes.count += 1 }
    }
}
