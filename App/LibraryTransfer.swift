import CoreTransferable
import Foundation
import SwiftUI
import TriceCore
import UniformTypeIdentifiers

// Send to iPhone (#9, P2-12): items or a folder go to another device as a Trice transfer, by
// AirDrop or through Files, and Trice there imports them with their titles, artists, folders,
// artwork, subtitles and where a video was (`Transfer` in TriceCore has the format).

extension UTType {
    /// A Trice transfer, which both apps declare in their Info.plist.
    static let triceTransfer = UTType(exportedAs: Transfer.typeIdentifier, conformingTo: .package)
}

/// What a transfer brings to an import: each media file's item, and the package, which is let go of
/// once the import is done, imported or not.
@MainActor
final class TransferImport {
    let package: URL
    /// Each item by its media file in the package.
    private let items: [URL: Transfer.Resolved]
    /// The package is iOS's copy in Trice's own inbox (`LibraryModel.isInInbox`), so it is deleted
    /// afterwards. Any other is the person's, and stays.
    let removesPackage: Bool
    private let accessing: Bool
    private var isFinished = false

    init(package: URL, items: [Transfer.Resolved], removesPackage: Bool, accessing: Bool) {
        self.package = package
        self.items = Dictionary(items.map { ($0.media.standardizedFileURL, $0) }, uniquingKeysWith: { first, _ in first })
        self.removesPackage = removesPackage
        self.accessing = accessing
    }

    func item(for url: URL) -> Transfer.Resolved? { items[url.standardizedFileURL] }

    /// Lets go of the package, once.
    func finish() {
        guard !isFinished else { return }
        isFinished = true
        if accessing { package.stopAccessingSecurityScopedResource() }
        if removesPackage { try? FileManager.default.removeItem(at: package) }
    }
}

/// Items to send, for the share sheet on iPhone and iPad: the transfer is packed only when a way to
/// send it is chosen.
struct SentItems: Transferable {
    let name: String
    let pack: @Sendable () async throws -> URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .triceTransfer) { items in
            SentTransferredFile(try await items.pack(), allowAccessingOriginalFile: true)
        }
        .suggestedFileName { $0.name + "." + Transfer.fileExtension }
    }
}

extension LibraryModel {
    // MARK: Sending

    /// Where transfers are packed before they go, in the app's temporary folder. Each launch deletes
    /// what is left of the last run's.
    static var transfersDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Transfers", isDirectory: true)
    }

    static func sweepTransfers() {
        try? FileManager.default.removeItem(at: transfersDirectory)
    }

    /// Packs the items `ids`, in that order, as a transfer named `name` ("Films"; by default the
    /// item's title, or "3 items"), and returns it. Items whose copy isn't on this device are left
    /// out. Each file is a clone of the library's, so this takes no time and no space.
    func makeTransfer(of ids: [UUID], named name: String? = nil) async throws -> URL {
        guard let library = openLibrary else { throw LibraryError.invalidCatalog }
        let chosen = ids.compactMap { id in videos.first { $0.id == id } }.filter { !missing.contains($0.id) }
        guard !chosen.isEmpty else { throw TransferError.nothingToSend }
        let sources = chosen.map { video in
            Transfer.Source(video: video, media: library.mediaURL(for: video), folder: folder(video.folderID),
                            artwork: library.artworkURL(for: video),
                            subtitles: video.subtitles.map { (subtitle: $0, url: library.subtitleURL(for: $0)) })
        }
        let title = name ?? (chosen.count == 1 ? chosen[0].title : "\(chosen.count) items")
        let directory = Self.transfersDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try await Task.detached(priority: .userInitiated) {
            try Transfer.write(sources, named: title, in: directory)
        }.value
    }

    /// What can be sent of `ids`: the items whose copy is on this device.
    func sendable(_ ids: [UUID]) -> [UUID] {
        ids.filter { id in !missing.contains(id) && videos.contains { $0.id == id } }
    }

    /// The items `ids` for the share sheet.
    func sentItems(_ ids: [UUID], named name: String? = nil) -> SentItems {
        let title = name ?? (ids.count == 1 ? videos.first { $0.id == ids[0] }?.title ?? "Item" : "\(ids.count) items")
        return SentItems(name: Transfer.fileName(title, fallback: "Trice items")) { [weak self] in
            guard let self else { throw TransferError.nothingToSend }
            return try await self.makeTransfer(of: ids, named: name)
        }
    }

    // MARK: Receiving

    /// Opens a transfer that came from AirDrop, Finder or another app: once the library is open its
    /// items are imported. On iPhone and iPad the copy iOS made of it in Trice's inbox goes afterwards.
    func openTransfer(_ url: URL) {
        Task {
            await load()
            guard isAvailable, !isReadOnly else { return }
            importTransfer(at: url)
        }
    }

    /// Whether `url` is iOS's copy of a file opened in Trice from AirDrop or another app: a file in the
    /// app's own inbox, `Documents/Inbox` in its container. Only such a copy is Trice's to delete once
    /// it is imported; a folder of the person's own named Inbox never counts. A Mac opens a file where
    /// it is, so there nothing is.
    static func isInInbox(_ url: URL) -> Bool {
        #if os(iOS)
        guard url.isFileURL, let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        else { return false }
        let inbox = documents.resolvingSymlinksInPath().standardizedFileURL.appendingPathComponent("Inbox").path
        return url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(inbox + "/")
        #else
        return false
        #endif
    }

    /// Imports a transfer's items: each into its folder, the library's folder of that name or a new one
    /// of its kind, or Unfiled, with its title, artist, YouTube link, artwork, subtitles, loudness and a
    /// video's place. Items the library has already are asked about first, as with any import. The
    /// import waits for one running, and says what it did when it is done. Only iOS's copy in Trice's
    /// inbox is deleted afterwards (`isInInbox`); any other transfer stays where it is.
    func importTransfer(at package: URL) {
        guard let library = openLibrary, !isReadOnly else { return }
        let removesPackage = Self.isInInbox(package)
        let accessing = package.startAccessingSecurityScopedResource()
        let videos = videos
        Task {
            do {
                let opened = try await Task.detached(priority: .userInitiated) { try Self.coordinatedOpen(package) }.value
                let transfer = TransferImport(package: package, items: opened.items, removesPackage: removesPackage,
                                              accessing: accessing)
                let media = opened.items.map(\.media)
                let found = await Task.detached(priority: .userInitiated) {
                    Self.duplicates(of: opened.items, in: videos, library: library)
                }.value
                let request = ImportRequest(urls: media, folderID: nil, transfer: transfer)
                guard !found.isEmpty else { return enqueueImport(request) }
                duplicateImport = DuplicateImport(request: request,
                                                  matches: found.map { (file: $0.0, video: $0.1, place: place(of: $0.1)) })
            } catch {
                if accessing { package.stopAccessingSecurityScopedResource() }
                if removesPackage { try? FileManager.default.removeItem(at: package) }
                let message = "“\(package.deletingPathExtension().lastPathComponent)” couldn't be imported. "
                    + error.localizedDescription
                backgroundProblem = BackgroundProblem(message: message)
                announce(message)
            }
        }
    }

    /// Reads a transfer inside coordinated access, so that one in iCloud Drive is downloaded first.
    nonisolated static func coordinatedOpen(_ package: URL) throws -> Transfer.Opened {
        var coordinationError: NSError?
        var result: Result<Transfer.Opened, any Error> = .failure(TransferError.unreadable)
        NSFileCoordinator().coordinate(readingItemAt: package, options: [.withoutChanges], error: &coordinationError) { url in
            result = Result { try Transfer.open(url) }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    /// The items of a transfer the library has already: the same YouTube video, or the same file.
    nonisolated static func duplicates(of items: [Transfer.Resolved], in videos: [Video],
                                       library: VideoLibrary) -> [(URL, Video)] {
        items.compactMap { item in
            let videoID = item.item.source.flatMap { YouTubeLink($0.absoluteString)?.videoID }
            let match = videoID.flatMap { LibraryDuplicates.downloads(of: $0, in: videos).first }
                ?? LibraryDuplicates.imports(of: item.media, in: videos, copy: { library.mediaURL(for: $0) }).first
            return match.map { (item.media, $0) }
        }
    }

    /// The folder a transferred item goes into: the library's folder of its name, else a new one of
    /// its kind; nil for Unfiled, or when a folder of that name can't be made. `made` keeps the
    /// folders found or made during one import.
    func folder(for info: Transfer.FolderInfo?, in library: VideoLibrary, made: inout [String: UUID]) async -> UUID? {
        guard let info else { return nil }
        let key = info.name.lowercased()
        if let id = made[key] { return id }
        let id: UUID?
        if let existing = folders.first(where: {
            $0.name.compare(info.name, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
        }) {
            id = existing.id
        } else {
            id = try? await library.createFolder(named: info.name, kind: info.kind).id
        }
        if let id { made[key] = id }
        return id
    }

    /// What a transfer says of an imported item besides its file: its subtitles, and a video's place
    /// and the date it was watched.
    func applyTransfer(_ resolved: Transfer.Resolved, to video: Video, in library: VideoLibrary) async {
        if !resolved.subtitles.isEmpty, !video.isAudio {
            let files = resolved.subtitles.map { (url: $0.url, language: $0.info.language, name: $0.info.name, shown: $0.info.shown) }
            _ = try? await library.adoptSubtitles(files, to: video.id)
        }
        if resolved.item.position != nil || resolved.item.watchedAt != nil {
            try? await library.restore([PlayState(id: video.id, position: resolved.item.position ?? 0,
                                                  watchedAt: resolved.item.watchedAt)])
        }
    }

    /// A transfer's import is done: its first item shows in its list, and VoiceOver says how many came.
    func transferImported(_ transfer: TransferImport, imported: [Video], of count: Int) {
        transfer.finish()
        guard let first = imported.first else { return }
        reveal(first.id)
        let name = "“\(transfer.package.deletingPathExtension().lastPathComponent)”"
        announce(imported.count == count ? "\(name) imported." : "Imported \(imported.count) of \(count) items of \(name).")
    }
}
