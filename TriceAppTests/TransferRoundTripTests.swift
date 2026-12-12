import AVFoundation
import Foundation
import Testing
import TriceCore
@testable import Trice

/// Send to iPhone (#9, P2-12), on the Mac and on iPhone and iPad alike: a song and a film with its
/// subtitles and place are packed as a Trice transfer in one library and imported into another,
/// into folders of the same names and kinds, with their titles, artists, subtitles and place. Sent
/// again, they are asked about as files the library has; from iOS's inbox, the transfer goes after.
@MainActor
@Suite(.serialized)
final class TransferRoundTripTests {
    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @Test func itemsGoToAnotherLibraryWithTheirFoldersAndDetails() async throws {
        // The library they come from: a song with its artist in a Music folder, a film with its own
        // subtitles and a place in a Video folder.
        let sender = LibraryModel(directory: root.appendingPathComponent("Sender"))
        await sender.load()
        let songs = try #require(try? await sender.createFolder(named: "Songs", kind: .music).get())
        let films = try #require(try? await sender.createFolder(named: "Films", kind: .video).get())
        let songFile = root.appendingPathComponent("Morning Song.m4a")
        try writeTone(to: songFile, seconds: 2)
        await sender.importFiles([songFile], into: songs.id)
        let filmFile = root.appendingPathComponent("Film.mp4")
        try await makeTestMovie(at: filmFile, seconds: 4)
        await sender.importFiles([filmFile], into: films.id)
        let song = try #require(sender.videos.first { $0.title == "Morning Song" })
        #expect(await sender.editDetails(of: song, title: "Morning Song", artist: "Trice Band", folderID: songs.id) == nil)
        let film = try #require(sender.videos.first { $0.title == "Film" })
        let subtitles = root.appendingPathComponent("Film.en.srt")
        try Data("1\n00:00:00,500 --> 00:00:01,500\nHello there.\n".utf8).write(to: subtitles)
        #expect(await sender.addSubtitles([subtitles], to: film.id) == nil)
        await sender.saveProgress(film, seconds: 1.5)
        #expect(sender.problem == nil && sender.backgroundProblem == nil)

        let package = try await sender.makeTransfer(of: [song.id, film.id], named: "Weekend")
        #expect(package.lastPathComponent == "Weekend.trice")
        #expect(package.path.hasPrefix(LibraryModel.transfersDirectory.path), "packed in the app's temporary folder")
        await #expect(throws: TransferError.nothingToSend) { try await sender.makeTransfer(of: [], named: "Nothing") }

        // The library they go to: the folders are made, each item goes into its own.
        let receiver = LibraryModel(directory: root.appendingPathComponent("Receiver"))
        await receiver.load()
        receiver.importTransfer(at: package)
        try await until("both items arrive") { receiver.videos.count == 2 && receiver.importTask == nil }
        #expect(receiver.problem == nil && receiver.backgroundProblem == nil)
        let music = try #require(receiver.folders.first { $0.name == "Songs" })
        let videos = try #require(receiver.folders.first { $0.name == "Films" })
        #expect(music.kind == .music && videos.kind == .video)
        let arrivedSong = try #require(receiver.videos.first { $0.title == "Morning Song" })
        #expect(arrivedSong.channel == "Trice Band" && arrivedSong.folderID == music.id && arrivedSong.isAudio)
        let arrivedFilm = try #require(receiver.videos.first { $0.title == "Film" })
        #expect(arrivedFilm.folderID == videos.id && abs(arrivedFilm.position - 1.5) < 0.2, "where it was")
        #expect(arrivedFilm.subtitles.map(\.language) == ["en"] && arrivedFilm.shownSubtitle == arrivedFilm.subtitles.first?.id)
        #expect(receiver.revealRequest == arrivedSong.id, "the first item shows in its list")
        #expect(FileManager.default.fileExists(atPath: package.path), "a transfer opened from elsewhere stays there")

        // Sent again: the library has them, and asks, as with any file it has.
        receiver.importTransfer(at: package)
        try await until("it asks about the items it has") { receiver.duplicateImport != nil }
        let duplicate = try #require(receiver.duplicateImport)
        #expect(duplicate.matches.count == 2 && duplicate.others.isEmpty)
        receiver.resolve(duplicate, .skip)
        try await until("nothing more is imported") { receiver.importTask == nil }
        #expect(receiver.videos.count == 2 && receiver.folders.count == 2, "and no folder is made twice")

        // A folder of the person's own named Documents/Inbox is no inbox of Trice's: a transfer opened
        // from there is imported and stays where it is, as every file of theirs does.
        let ownInbox = root.appendingPathComponent("Documents/Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: ownInbox, withIntermediateDirectories: true)
        let kept = ownInbox.appendingPathComponent("Weekend.trice")
        try FileManager.default.copyItem(at: package, to: kept)
        #expect(!LibraryModel.isInInbox(kept))
        let third = LibraryModel(directory: root.appendingPathComponent("Third"))
        await third.load()
        third.openTransfer(kept)
        try await until("the items arrive") { third.videos.count == 2 && third.importTask == nil }
        #expect(FileManager.default.fileExists(atPath: kept.appendingPathComponent("Contents.json").path),
                "the person's own transfer stays")
    }

    /// iOS hands Trice a copy of a file opened in it from AirDrop or another app, in the app's own
    /// inbox: that copy goes once it is imported. A Mac opens files where they are and keeps them all.
    @Test func onlyIOSCopyInTheAppsOwnInboxGoesOnceImported() async throws {
        let documents = try #require(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first)
        let inbox = documents.appendingPathComponent("Inbox", isDirectory: true)
        let copy = inbox.appendingPathComponent("Clip \(UUID().uuidString).trice")
        #if os(iOS)
        let package = try await sentClip()
        let madeInbox = !FileManager.default.fileExists(atPath: inbox.path)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: madeInbox ? inbox : copy) }
        try FileManager.default.copyItem(at: package, to: copy)
        #expect(LibraryModel.isInInbox(copy))
        let model = LibraryModel(directory: root.appendingPathComponent("Receiver"))
        await model.load()
        model.openTransfer(copy)
        try await until("the clip arrives") { model.videos.count == 1 && model.importTask == nil }
        try await until("iOS's copy goes") { !FileManager.default.fileExists(atPath: copy.path) }
        #expect(FileManager.default.fileExists(atPath: package.path), "the transfer it was copied from stays")
        #else
        #expect(!LibraryModel.isInInbox(copy), "the Mac gets no inbox copies")
        #endif
    }

    /// A transfer of one generated clip, from a library of its own.
    private func sentClip() async throws -> URL {
        let sender = LibraryModel(directory: root.appendingPathComponent("Sender"))
        await sender.load()
        let clip = root.appendingPathComponent("Clip.mp4")
        try await makeTestMovie(at: clip, seconds: 2)
        await sender.importFiles([clip])
        let video = try #require(sender.videos.first)
        return try await sender.makeTransfer(of: [video.id], named: "Clip")
    }

    /// A transfer that can't be read says so in the banner below the list, and imports nothing.
    @Test func aDamagedTransferSaysSo() async throws {
        let package = root.appendingPathComponent("Broken.trice")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: package.appendingPathComponent("Contents.json"))
        let model = LibraryModel(directory: root.appendingPathComponent("Library"))
        await model.load()
        model.startImport([package])
        try await until("the banner says so") { model.backgroundProblem != nil }
        #expect(model.backgroundProblem?.message.contains("“Broken” couldn't be imported") == true)
        #expect(model.videos.isEmpty && model.problem == nil)
    }

    private func writeTone(to url: URL, seconds: Double) throws {
        let rate = 44_100.0
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
                                                               AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000],
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(rate * seconds)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for channel in 0..<2 {
            let data = try #require(buffer.floatChannelData?[channel])
            for index in 0..<Int(frames) { data[index] = Float(0.2 * sin(2 * .pi * 440 * Double(index) / rate)) }
        }
        try file.write(from: buffer)
    }

    private func until(_ what: Comment, within seconds: Double = 30, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            try #require(Date() < deadline, what)
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
