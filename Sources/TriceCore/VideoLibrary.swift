import Foundation

public struct Video: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public let fileName: String
    public let duration: Double
    public let byteCount: Int64
    public let importedAt: Date
    public var position: Double
    public var lastPlayedAt: Date?
    /// Where a downloaded video came from, such as its YouTube watch page. Nil for imported files.
    public var sourceURL: URL? = nil
    /// The folder the item is in; nil means it is in no folder, which the library shows as Unfiled.
    public var folderID: UUID? = nil
    /// The YouTube channel a downloaded item came from, which also stands as its artist. Nil for
    /// imported files.
    public var channel: String? = nil
    /// When the video was last played past 95% or marked as watched; nil while it is unwatched.
    /// Music is never watched.
    public var watchedAt: Date? = nil
    /// How loud the item is, as integrated loudness in LUFS: as YouTube states it for a download,
    /// or as Trice measured it. Nil until it is known. Even Loudness plays music by it.
    public var loudness: Double? = nil
    /// The subtitle shown while the video plays, one of `subtitles`; nil for none of them.
    public var shownSubtitle: UUID? = nil
    /// `subtitles` as the catalog stores them: only when there are any.
    var addedSubtitles: [Subtitle]? = nil

    /// The subtitle files added to the video, in the order they were added. They go with it when
    /// it is removed, come back with Undo and stay when it is re-imported.
    public var subtitles: [Subtitle] {
        get { addedSubtitles ?? [] }
        set { addedSubtitles = newValue.isEmpty ? nil : newValue }
    }

    public var progress: Double { min(1, max(0, position / duration)) }
    public var isWatched: Bool { watchedAt != nil }

    enum CodingKeys: String, CodingKey {
        case id, title, fileName, duration, byteCount, importedAt, position, lastPlayedAt, sourceURL, folderID, channel
        case watchedAt, loudness, shownSubtitle
        case addedSubtitles = "subtitles"
    }
}

extension Video {
    /// Reads an entry as the catalog has always stored it. What version 5 added, the loudness and
    /// the subtitles, is read leniently: a value that can't be read is left out rather than losing
    /// the item, and a subtitle that can't be read is dropped on its own.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        fileName = try container.decode(String.self, forKey: .fileName)
        duration = try container.decode(Double.self, forKey: .duration)
        byteCount = try container.decode(Int64.self, forKey: .byteCount)
        importedAt = try container.decode(Date.self, forKey: .importedAt)
        position = try container.decode(Double.self, forKey: .position)
        lastPlayedAt = try container.decodeIfPresent(Date.self, forKey: .lastPlayedAt)
        sourceURL = try container.decodeIfPresent(URL.self, forKey: .sourceURL)
        folderID = try container.decodeIfPresent(UUID.self, forKey: .folderID)
        channel = try container.decodeIfPresent(String.self, forKey: .channel)
        watchedAt = try container.decodeIfPresent(Date.self, forKey: .watchedAt)
        loudness = (try? container.decodeIfPresent(Double.self, forKey: .loudness)) ?? nil
        shownSubtitle = (try? container.decodeIfPresent(UUID.self, forKey: .shownSubtitle)) ?? nil
        let stored = (try? container.decodeIfPresent([ReadableSubtitle].self, forKey: .addedSubtitles)) ?? nil
        addedSubtitles = stored?.compactMap(\.value)
    }

    /// One subtitle entry, or nil when it can't be read.
    private struct ReadableSubtitle: Decodable {
        let value: Subtitle?
        init(from decoder: any Decoder) throws { value = try? Subtitle(from: decoder) }
    }
}

/// Where an item is in its playback: its saved position and whether it was watched. Undo puts it
/// back after Mark as Watched or Unwatched.
public struct PlayState: Sendable, Hashable {
    public let id: UUID
    public let position: Double
    public let watchedAt: Date?

    public init(id: UUID, position: Double, watchedAt: Date?) {
        self.id = id
        self.position = position
        self.watchedAt = watchedAt
    }
}

/// Items taken out of the library, as they were, with their copies, artwork and frames kept aside
/// so that `VideoLibrary.restore(_:)` can bring them back for Undo. `VideoLibrary.discard(_:)`
/// deletes what was kept, and a launch deletes anything still kept from an earlier run.
public struct RemovedItems: Sendable, Equatable {
    public let videos: [Video]
    /// Where the items were in playlists, which they leave with the library.
    public var places: [PlaylistPlace] = []

    public var isEmpty: Bool { videos.isEmpty }
    public var ids: Set<UUID> { Set(videos.map(\.id)) }
}

/// A deleted folder, for Undo: the folder, the items it held that are Unfiled now, and the items
/// deleted with it.
public struct DeletedFolder: Sendable, Equatable {
    public let folder: Folder
    public let unfiled: Set<UUID>
    public let removed: RemovedItems
}

public enum LibraryError: LocalizedError, Equatable {
    case invalidCatalog, invalidVideo, unsupportedFileType, missingVideo, emptyTitle, newerLibrary
    case notEnoughSpace(needed: Int64, available: Int64)
    case missingFolder, emptyFolderName, folderNameTooLong
    case duplicateFolderName(String)
    case reservedFolderName(String)
    case unsupportedSubtitleType, invalidSubtitles, subtitlesNeedAPicture
    case missingPlaylist, emptyPlaylistName, playlistNameTooLong
    case duplicatePlaylistName(String)

    public var errorDescription: String? {
        switch self {
        case .invalidCatalog: "The library could not be read. Your videos have been kept."
        case .invalidVideo: "This file could not be played. It may be damaged or use an unsupported codec."
        case .unsupportedFileType:
            "Trice can import MP4, MOV and M4V videos, and M4A, MP3, AAC, WAV, AIFF and FLAC audio files."
        case .missingVideo: "This video is no longer in the library."
        case .emptyTitle: "Enter a name for this video."
        case .newerLibrary:
            "This library was saved by a newer version of Trice. Update Trice to import, rename or remove videos."
        case let .notEnoughSpace(needed, available):
            "There isn't enough free space to import this video. It needs \(Self.size(needed)) and "
                + "\(Self.size(available)) is free."
        case .missingFolder: "This folder is no longer in the library."
        case .emptyFolderName: "Enter a name for this folder."
        case .folderNameTooLong: "Folder names can be up to \(Folder.maximumNameLength) characters long."
        case let .duplicateFolderName(name): "There's already a folder named “\(name)”. Choose another name."
        case let .reservedFolderName(name):
            "“\(name)” is already in the sidebar. Choose another name for this folder."
        case .unsupportedSubtitleType: "Trice can add subtitles from SRT and WebVTT (.vtt) files."
        case .invalidSubtitles: "These subtitles could not be read. The file may be damaged or not a subtitle file."
        case .subtitlesNeedAPicture: "Subtitles can be added to videos, not to sound files."
        case .missingPlaylist: "This playlist is no longer in the library."
        case .emptyPlaylistName: "Enter a name for this playlist."
        case .playlistNameTooLong: "Playlist names can be up to \(Playlist.maximumNameLength) characters long."
        case let .duplicatePlaylistName(name): "There's already a playlist named “\(name)”. Choose another name."
        }
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// What opening the library had to do. Nothing is deleted to get a library open: a catalog that
/// had to change is kept next to `library.json`, and copies whose entries were lost stay in
/// `Media/` until they are added back with `VideoLibrary.adopt`.
public struct LibraryHealth: Sendable, Equatable {
    /// The catalog was saved by a newer version of Trice. Videos can be watched, but nothing is
    /// written (not even progress), so the newer version finds its catalog as it left it.
    public var isReadOnly = false
    /// The catalog could not be decoded at all. It was moved aside and the library starts empty;
    /// its copies are still in `Media/`.
    public var catalogWasUnreadable = false
    /// Where the original catalog was kept, when it had to be moved aside or rewritten.
    public var preservedCatalog: URL?
    /// Entries that could not be used. Their copies stay in `Media/`.
    public var droppedEntries = 0
    /// Entries whose title, saved position, source or channel was invalid and has been reset.
    public var repairedEntries = 0
    /// Folders that could not be used. Their items are Unfiled now.
    public var droppedFolders = 0
    /// Folders whose name was empty, too long or taken by another folder, and has been changed.
    public var renamedFolders = 0
    /// Items whose folder is not in the catalog. They are Unfiled now.
    public var unfiledEntries = 0
    /// Playlists that could not be used. Their items are still in the library.
    public var droppedPlaylists = 0
    /// Playlists whose name was empty, too long or taken by another playlist, or that listed an item
    /// twice or one the library doesn't have, and have been put right.
    public var repairedPlaylists = 0
    /// The catalog was saved by an older version of Trice, in this format version, and has been
    /// brought up to date. Nothing in it is lost.
    public var upgradedFromVersion: Int?
    /// Where the catalog was kept as the older version saved it, before it was upgraded.
    public var upgradeBackup: URL?
    /// The folders the upgrade from a catalog without folders made: Videos, with every item, and
    /// Music, empty, so music videos can be dragged apart from films. A sound file in such a
    /// catalog would go into Music.
    public var createdFolders: [Folder] = []

    public init() {}

    /// Whether opening the library had to change what the catalog says, so that it is kept as it
    /// was and written again.
    public var needsRepair: Bool {
        droppedEntries + repairedEntries + droppedFolders + renamedFolders + unfiledEntries + droppedPlaylists
            + repairedPlaylists > 0
    }
}

/// A copy that has been written to `Media/` under a staging name but is not part of the library yet.
public struct StagedImport: Sendable, Equatable {
    public let id: UUID
    /// The name the copy gets once its catalog entry is committed.
    public let fileName: String
    public let url: URL
    public let title: String
    public let byteCount: Int64
    public var sourceURL: URL? = nil
    /// The folder the item goes into. If that folder is gone by the time the import is committed,
    /// the item is Unfiled.
    public var folderID: UUID? = nil
    /// The YouTube channel of a download.
    public var channel: String? = nil
    /// Artwork was staged with the copy, as `Artwork/.importing-<id>.jpg`. It becomes the item's
    /// artwork when the import is committed.
    public var hasArtwork = false
    /// The loudness YouTube states for a download, in LUFS.
    public var loudness: Double? = nil
}

/// Owns imported copies only. A failed catalog write leaves the previous library intact.
///
/// Imports are copied to `Media/.importing-<file name>` outside the actor, then committed:
/// the catalog is written first and the copy is renamed afterwards. A launch completes any
/// import whose catalog entry was written but whose rename was interrupted.
///
/// Copies are read through `NSFileCoordinator`, so files from iCloud Drive and other file
/// providers are downloaded before they are read. A copy on the same volume is an APFS clone,
/// which is instant and uses no extra space; any other copy first checks free space and then
/// reports progress and can be cancelled.
///
/// Imported copies are kept out of iCloud and computer backups: they duplicate files the user
/// already has and can be very large. `library.json` (titles and progress) is backed up, so after
/// a restore the library lists videos whose copy is not on the device until they are re-imported.
///
/// An item may have artwork, such as a download's YouTube thumbnail, in `Artwork/<id>.jpg` next to
/// `Media/`. It is staged and committed with the copy and kept out of backups the same way, and it
/// goes when its item is removed. A video without artwork gets a frame of its own in
/// `Artwork/Frames/` when one is first asked for (`frame(for:)`); it goes with its item too.
///
/// Opening a library sweeps leftovers of interrupted work from `Media/` and `Artwork/`, so a
/// process must keep one `VideoLibrary` per directory and not open a second one while an import is
/// running.
public actor VideoLibrary {
    /// Everything the catalog lists: the folders, and the items, each in one folder or in none.
    struct Contents: Sendable, Equatable {
        var folders: [Folder] = []
        var videos: [Video] = []
        var playlists: [Playlist] = []
    }

    private struct Catalog: Encodable {
        let version: Int
        let folders: [Folder]
        let videos: [Video]
        let playlists: [Playlist]
    }

    private struct CatalogHeader: Decodable { let version: Int }

    /// Any version of the catalog. Version 1 has no folders, and versions before 6 no playlists.
    private struct StoredCatalog: Decodable {
        let version: Int
        let folders: [Lossy<Folder>]
        /// The catalog has a list of folders, but it could not be read at all.
        let foldersUnreadable: Bool
        let videos: [Lossy<Video>]
        let playlists: [Lossy<Playlist>]
        /// The catalog has a list of playlists, but it could not be read at all.
        let playlistsUnreadable: Bool

        private enum CodingKeys: String, CodingKey { case version, folders, videos, playlists }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            videos = try container.decode([Lossy<Video>].self, forKey: .videos)
            let list = container.contains(.folders) ? try? container.decode([Lossy<Folder>].self, forKey: .folders) : []
            folders = list ?? []
            foldersUnreadable = list == nil
            let playlistList = container.contains(.playlists)
                ? try? container.decode([Lossy<Playlist>].self, forKey: .playlists) : []
            playlists = playlistList ?? []
            playlistsUnreadable = playlistList == nil
        }
    }

    /// Decodes one entry without failing the whole catalog.
    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
    }

    private enum LoadedCatalog {
        /// `repairs` counts what had to change; `version` is the format the catalog was saved in.
        case current(Contents, version: Int, repairs: LibraryHealth)
        case newer(Contents)
        case unreadable
    }

    /// 1: the items. 2: folders, and the folder of each item. 3: sound files, and the channel of a
    /// download. 4: the date each video was watched. 5: each item's loudness, and a video's own
    /// subtitles and the one shown. 6: playlists. An older Trice would drop what it doesn't know if
    /// it rewrote the catalog, so it opens a newer one read-only.
    static let catalogVersion = 6

    /// Test seams. The defaults are what the app uses.
    struct Options: Sendable {
        var allowsCloning = true
        var availableCapacity: @Sendable (URL) throws -> Int64? = VideoLibrary.importantCapacity
        /// Space left free after a real copy, so an import never fills the device.
        var spaceMargin: Int64 = 200 * 1024 * 1024
    }

    static let videoExtensions: Set<String> = ["mp4", "mov", "m4v"]
    /// Sound files, which play as music outside folders (`Video.isAudio`).
    static let audioExtensions: Set<String> = ["m4a", "mp3", "aac", "wav", "aif", "aiff", "flac"]
    static let mediaExtensions = videoExtensions.union(audioExtensions)
    /// Artwork is a JPEG of up to this size; a YouTube thumbnail is far smaller.
    static let maximumArtworkBytes = 5 * 1024 * 1024
    static let importingPrefix = ".importing-"
    static let removingPrefix = ".removing-"

    public nonisolated let directory: URL
    public nonisolated let health: LibraryHealth
    /// How many backup flags opening the library had to set again: none, unless files were
    /// restored or moved since the last launch.
    nonisolated let backupFlagsSet: Int
    private nonisolated let options: Options
    private var contents: Contents
    /// Playback progress kept in memory since the catalog was last written (`saveProgress()`).
    private var hasUnsavedProgress = false
    private nonisolated var catalogURL: URL { directory.appendingPathComponent("library.json") }
    public nonisolated var mediaDirectory: URL { directory.appendingPathComponent("Media", isDirectory: true) }
    public nonisolated var artworkDirectory: URL { directory.appendingPathComponent("Artwork", isDirectory: true) }
    /// Where each video's own subtitles are kept, `<subtitle id>.mov`: small, so they are backed up
    /// with the catalog.
    public nonisolated var subtitlesDirectory: URL { directory.appendingPathComponent("Subtitles", isDirectory: true) }

    public init(directory: URL) throws {
        try self.init(directory: directory, options: Options())
    }

    init(directory: URL, options: Options) throws {
        self.directory = directory
        self.options = options
        let fileManager = FileManager.default
        let catalog = directory.appendingPathComponent("library.json")
        let media = directory.appendingPathComponent("Media", isDirectory: true)
        let artwork = directory.appendingPathComponent("Artwork", isDirectory: true)
        try fileManager.createDirectory(at: media, withIntermediateDirectories: true)
        // Artwork is optional: a library opens even if its folder can't be made.
        try? fileManager.createDirectory(at: artwork, withIntermediateDirectories: true)
        var health = LibraryHealth()
        var contents = Contents()
        var needsWrite = false
        if fileManager.fileExists(atPath: catalog.path) {
            let data: Data
            do { data = try Data(contentsOf: catalog) } catch { throw LibraryError.invalidCatalog }
            switch Self.decodeCatalog(data) {
            case .unreadable:
                health.catalogWasUnreadable = true
                health.preservedCatalog = try Self.preserve(catalog, in: directory, as: "library-damaged", moving: true)
                needsWrite = true
            case let .current(loaded, version, repairs):
                contents = loaded
                health = repairs
                if repairs.needsRepair {
                    health.preservedCatalog = try Self.preserve(catalog, in: directory, as: "library-damaged", moving: false)
                    needsWrite = true
                }
                if version < Self.catalogVersion {
                    // An older app can't open the upgraded catalog for writing, so the catalog as it
                    // saved it is kept next to library.json.
                    health.upgradedFromVersion = version
                    health.upgradeBackup = try health.preservedCatalog
                        ?? Self.preserve(catalog, in: directory, as: "library-v\(version)", moving: false)
                    needsWrite = true
                    if version < 2, contents.folders.isEmpty {
                        health.createdFolders = Self.fileIntoFirstFolders(&contents)
                    }
                }
            case let .newer(loaded):
                contents = loaded
                health.isReadOnly = true
            }
        }
        if !health.isReadOnly {
            Self.finishInterruptedWork(for: contents.videos, in: media, artwork: artwork)
            // With an unreadable catalog it is unknown which leftovers were committed, so nothing
            // is deleted on this launch; the next launch sweeps against the rebuilt catalog.
            if !health.catalogWasUnreadable {
                Self.sweep(media, listing: contents.videos)
                Self.sweepArtwork(artwork, media: media, listing: contents.videos)
                Self.sweepFrames(Self.framesDirectory(in: artwork), listing: contents.videos)
                Self.sweepSubtitles(directory.appendingPathComponent("Subtitles", isDirectory: true), listing: contents.videos)
            }
        }
        // Checked at every launch: the flag can be lost when files are restored or moved.
        var kept = [media, artwork]
        for video in contents.videos {
            let file = media.appendingPathComponent(video.fileName)
            if fileManager.fileExists(atPath: file.path) { kept.append(file) }
            let picture = artwork.appendingPathComponent(Self.artworkName(video.id))
            if fileManager.fileExists(atPath: picture.path) { kept.append(picture) }
        }
        backupFlagsSet = kept.filter { Self.setBackupFlag($0) == .set }.count
        if needsWrite { try Self.write(contents, to: catalog) }
        self.health = health
        self.contents = contents
    }

    public func allVideos() -> [Video] { contents.videos.sorted { $0.importedAt > $1.importedAt } }

    /// The folders, by name.
    public func allFolders() -> [Folder] { Folder.sorted(contents.folders) }

    /// The playlists, by name.
    public func allPlaylists() -> [Playlist] { Playlist.sorted(contents.playlists) }

    public nonisolated func mediaURL(for video: Video) -> URL { mediaDirectory.appendingPathComponent(video.fileName) }

    /// The item's artwork, such as a download's YouTube thumbnail: a JPEG in `Artwork/`. Nil when
    /// the item has none.
    public nonisolated func artworkURL(for video: Video) -> URL? {
        let file = artworkFile(for: video.id)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// Videos whose copy is not on this device, for example after restoring a backup (copies are
    /// not backed up). Re-import one with `commitImport(_:duration:replacing:)` or remove it.
    public func missingVideoIDs() -> Set<UUID> {
        Set(contents.videos.filter { !FileManager.default.fileExists(atPath: mediaURL(for: $0).path) }.map(\.id))
    }

    /// Copies `source` into `Media/` under a staging name. Runs outside the actor, so playback
    /// saves and other library calls are not held up by a long copy. `progress` is called with
    /// the copied fraction, from a background thread. Cancelling the calling task stops the copy
    /// and removes what was written.
    ///
    /// The video is named after the file unless `title` is given; `sourceURL` and `channel` are
    /// kept with it, and it goes into the folder `folderID` when it is committed. `artwork`, a JPEG
    /// such as a download's thumbnail, is copied next to the copy and becomes the item's artwork at
    /// the commit; anything that isn't a JPEG of up to 5 MB is left out, and never fails the import.
    /// `loudness`, in LUFS, is what YouTube states for a download.
    public nonisolated func stageImport(from source: URL, title: String? = nil, sourceURL: URL? = nil,
                                        channel: String? = nil, artwork: URL? = nil, folderID: UUID? = nil,
                                        loudness: Double? = nil,
                                        progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> StagedImport {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        let ext = source.pathExtension.lowercased()
        guard source.isFileURL, Self.mediaExtensions.contains(ext) else { throw LibraryError.unsupportedFileType }
        let id = UUID()
        let fileName = id.uuidString.lowercased() + "." + ext
        let staging = mediaDirectory.appendingPathComponent(Self.importingPrefix + fileName)
        let name = (title ?? source.deletingPathExtension().lastPathComponent).trimmingCharacters(in: .whitespacesAndNewlines)
        let control = CopyControl(progress: progress)
        let options = options
        do {
            let bytes = try await withTaskCancellationHandler {
                try await Self.coordinatedRead(source, control: control) { readable in
                    try Self.copy(readable, to: staging, control: control, options: options)
                }
            } onCancel: {
                control.cancel()
            }
            var staged = StagedImport(id: id, fileName: fileName, url: staging,
                                      title: name.isEmpty ? "Untitled video" : String(name.prefix(200)), byteCount: bytes,
                                      sourceURL: sourceURL, folderID: folderID, channel: Self.cleanedChannel(channel))
            if let artwork { staged.hasArtwork = Self.stageArtwork(artwork, at: stagedArtworkFile(for: id)) }
            staged.loudness = loudness.flatMap(Loudness.validated)
            return staged
        } catch {
            try? FileManager.default.removeItem(at: staging)
            if control.isCancelled { throw CancellationError() }
            throw error
        }
    }

    /// Adds a staged copy to the library. The catalog is written before the copy gets its final
    /// name, so an interrupted import is either completed or cleaned up at the next launch. The
    /// item goes into the staged folder, or is Unfiled if that folder was deleted meanwhile.
    ///
    /// With `replacing`, the copy takes over that video's title, import date, saved position,
    /// last-played date, folder, channel and subtitles, and its artwork unless it brings its own:
    /// this is how a video whose copy is missing is re-imported. The old entry, and its old copy if
    /// there is one, go in the same commit.
    public func commitImport(_ staged: StagedImport, duration: Double, replacing replaced: UUID? = nil) throws -> Video {
        guard duration.isFinite, duration > 0, isOwnStaging(staged),
              FileManager.default.fileExists(atPath: staged.url.path) else { throw LibraryError.invalidVideo }
        var video = Video(id: staged.id, title: staged.title, fileName: staged.fileName, duration: duration,
                          byteCount: staged.byteCount, importedAt: Date(), position: 0, sourceURL: staged.sourceURL,
                          folderID: existingFolder(staged.folderID), channel: Self.cleanedChannel(staged.channel),
                          loudness: staged.loudness)
        var oldCopy: (file: URL, staging: URL)?
        var oldArtwork: URL?
        if let replaced {
            guard let old = contents.videos.first(where: { $0.id == replaced }) else { throw LibraryError.missingVideo }
            video = Video(id: staged.id, title: old.title, fileName: staged.fileName, duration: duration,
                          byteCount: staged.byteCount, importedAt: old.importedAt,
                          position: old.position < duration ? old.position : 0, lastPlayedAt: old.lastPlayedAt,
                          sourceURL: staged.sourceURL ?? old.sourceURL, folderID: old.folderID,
                          channel: Self.cleanedChannel(staged.channel) ?? old.channel, loudness: staged.loudness,
                          shownSubtitle: old.shownSubtitle, addedSubtitles: old.addedSubtitles)
            oldArtwork = artworkURL(for: old)
            let file = mediaURL(for: old)
            if FileManager.default.fileExists(atPath: file.path) {
                let staging = mediaDirectory.appendingPathComponent(Self.removingPrefix + old.id.uuidString)
                try FileManager.default.moveItem(at: file, to: staging)
                oldCopy = (file, staging)
            }
        }
        var next = contents
        next.videos = next.videos.filter { $0.id != replaced } + [video]
        if let replaced {
            // The new copy takes the old one's places in its playlists.
            for index in next.playlists.indices {
                next.playlists[index].items = next.playlists[index].items.map { $0 == replaced ? video.id : $0 }
            }
        }
        do { try commit(next) }
        catch {
            if let oldCopy { try? FileManager.default.moveItem(at: oldCopy.staging, to: oldCopy.file) }
            throw error
        }
        if let oldCopy { try? FileManager.default.removeItem(at: oldCopy.staging) }
        if let replaced { try? FileManager.default.removeItem(at: frameFile(for: replaced)) }
        try? FileManager.default.moveItem(at: staged.url, to: mediaURL(for: video))
        Self.excludeFromBackup(mediaURL(for: video))
        placeArtwork(of: staged, replacing: oldArtwork)
        return video
    }

    /// Deletes a staged copy, and its artwork, that will not be committed.
    public nonisolated func discard(_ staged: StagedImport) {
        guard isOwnStaging(staged) else { return }
        try? FileManager.default.removeItem(at: staged.url)
        try? FileManager.default.removeItem(at: stagedArtworkFile(for: staged.id))
    }

    /// Stages and commits in one call; the copy is discarded if the commit fails.
    public func importVideo(from source: URL, duration: Double, into folderID: UUID? = nil) async throws -> Video {
        guard duration.isFinite, duration > 0 else { throw LibraryError.invalidVideo }
        let staged = try await stageImport(from: source, folderID: folderID)
        do { return try commitImport(staged, duration: duration) }
        catch { discard(staged); throw error }
    }

    public func rename(_ id: UUID, to name: String) throws {
        let title = try Self.validatedTitle(name)
        guard let index = contents.videos.firstIndex(where: { $0.id == id }) else { throw LibraryError.missingVideo }
        var next = contents
        next.videos[index].title = title
        try commit(next)
    }

    /// What the Info sheet edits, in one commit: the title (trimmed, 1 to 200 characters), the
    /// artist or channel (trimmed; empty removes it) and the folder, nil for Unfiled. Returns the
    /// item as saved.
    @discardableResult
    public func editDetails(_ id: UUID, title: String, channel: String?, folderID: UUID?) throws -> Video {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        let title = try Self.validatedTitle(title)
        guard let index = contents.videos.firstIndex(where: { $0.id == id }) else { throw LibraryError.missingVideo }
        if let folderID, !contents.folders.contains(where: { $0.id == folderID }) { throw LibraryError.missingFolder }
        var next = contents
        next.videos[index].title = title
        next.videos[index].channel = Self.cleanedChannel(channel)
        next.videos[index].folderID = folderID
        try commit(next)
        return next.videos[index]
    }

    /// Saves where playback is and when the item was last played, and returns the item as it is
    /// now; nil, with nothing saved, in a read-only library, so playback never fails over a newer
    /// catalog.
    /// - Music keeps no position, so a song always starts from the beginning and never shows
    ///   progress, and it is never watched.
    /// - A video played past 95% is watched: it is marked with the date and starts from the
    ///   beginning next time.
    ///
    /// With `saving` false the change stays in memory, and the catalog is written by
    /// `saveProgress()` or the next change, so a save every few seconds of playback doesn't
    /// rewrite it each time.
    @discardableResult
    public func recordPlayback(_ id: UUID, at seconds: Double, saving: Bool = true) throws -> Video? {
        guard !health.isReadOnly, seconds.isFinite, seconds >= 0 else { return nil }
        guard let index = contents.videos.firstIndex(where: { $0.id == id }) else { throw LibraryError.missingVideo }
        var next = contents
        let video = next.videos[index]
        let isMusic = video.playbackKind(among: next.folders) == .music
        let finished = !isMusic && Video.isFinished(at: seconds, duration: video.duration)
        next.videos[index].position = isMusic || finished ? 0 : min(seconds, video.duration)
        next.videos[index].lastPlayedAt = Date()
        if finished { next.videos[index].watchedAt = Date() }
        if saving {
            try commit(next)
        } else {
            contents = next
            hasUnsavedProgress = true
        }
        return next.videos[index]
    }

    /// Writes the progress `recordPlayback(_:at:saving:)` kept in memory, if there is any.
    public func saveProgress() throws {
        guard hasUnsavedProgress, !health.isReadOnly else { return }
        try commit(contents)
    }

    /// Marks videos as watched, now, or as unwatched. Either way each starts from the beginning
    /// next time; a video already watched keeps its date. Returns how they were, for Undo.
    @discardableResult
    public func setWatched(_ ids: Set<UUID>, _ watched: Bool) throws -> [PlayState] {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        guard !ids.isEmpty, ids.isSubset(of: Set(contents.videos.map(\.id))) else { throw LibraryError.missingVideo }
        var next = contents
        var before: [PlayState] = []
        let now = Date()
        for index in next.videos.indices where ids.contains(next.videos[index].id) {
            let video = next.videos[index]
            before.append(PlayState(id: video.id, position: video.position, watchedAt: video.watchedAt))
            next.videos[index].position = 0
            next.videos[index].watchedAt = watched ? video.watchedAt ?? now : nil
        }
        try commit(next)
        return before
    }

    /// Puts back the positions and watched dates `states` hold, for the items still in the
    /// library.
    public func restore(_ states: [PlayState]) throws {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        var next = contents
        for state in states {
            guard let index = next.videos.firstIndex(where: { $0.id == state.id }) else { continue }
            next.videos[index].position = min(max(0, state.position), next.videos[index].duration)
            next.videos[index].watchedAt = state.watchedAt
        }
        try commit(next)
    }

    public func remove(_ id: UUID) throws {
        try remove([id] as Set<UUID>)
    }

    /// Removes items with their copies and progress, in one commit. Nothing is removed if one of
    /// them is no longer in the library.
    public func remove(_ ids: Set<UUID>) throws {
        discard(try removeKeepingCopies(ids))
    }

    /// Removes items with their progress, in one commit, and keeps their copies, artwork and
    /// frames aside for Undo: `restore(_:)` brings the items back as they were, `discard(_:)`
    /// deletes what was kept. Nothing is removed if one of them is no longer in the library.
    public func removeKeepingCopies(_ ids: Set<UUID>) throws -> RemovedItems {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        let removed = contents.videos.filter { ids.contains($0.id) }
        guard !ids.isEmpty, removed.count == ids.count else { throw LibraryError.missingVideo }
        var next = contents
        next.videos.removeAll { ids.contains($0.id) }
        let places = PlaylistPlace.takeOut(ids, from: &next.playlists)
        try commit(next, settingAside: removed)
        return RemovedItems(videos: removed, places: places)
    }

    /// Brings removed items back as they were: title, progress, dates, channel and folder (or
    /// Unfiled if the folder is gone), their places in the playlists still there, and their copies,
    /// artwork and frames. Items already back are left as they are. Returns the items restored.
    @discardableResult
    public func restore(_ removed: RemovedItems) throws -> [Video] {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        let listed = Set(contents.videos.map(\.id))
        var returning = removed.videos.filter { !listed.contains($0.id) }
        guard !returning.isEmpty else { return [] }
        for index in returning.indices { returning[index].folderID = existingFolder(returning[index].folderID) }
        var next = contents
        next.videos += returning
        PlaylistPlace.putBack(removed.places, returning: Set(returning.map(\.id)), into: &next.playlists)
        // The catalog first: a launch completes a restore cut off before its copies are back.
        try commit(next)
        for video in returning {
            let kept = mediaDirectory.appendingPathComponent(Self.removingPrefix + video.id.uuidString)
            let file = mediaURL(for: video)
            if FileManager.default.fileExists(atPath: kept.path), !FileManager.default.fileExists(atPath: file.path) {
                try? FileManager.default.moveItem(at: kept, to: file)
            }
        }
        return returning
    }

    /// Deletes the copies, artwork, frames and subtitles `removeKeepingCopies(_:)` kept aside, once
    /// the items can no longer be restored. An item that is back in the library keeps them.
    public func discard(_ removed: RemovedItems) {
        let listed = Set(contents.videos.map(\.id))
        for video in removed.videos where !listed.contains(video.id) {
            try? FileManager.default.removeItem(at: mediaDirectory.appendingPathComponent(Self.removingPrefix + video.id.uuidString))
            try? FileManager.default.removeItem(at: artworkFile(for: video.id))
            try? FileManager.default.removeItem(at: frameFile(for: video.id))
            for subtitle in video.subtitles { try? FileManager.default.removeItem(at: subtitleURL(for: subtitle)) }
        }
    }

    // MARK: Subtitles and loudness

    /// The subtitle movie of `subtitle`, in `Subtitles/`.
    public nonisolated func subtitleURL(for subtitle: Subtitle) -> URL {
        subtitlesDirectory.appendingPathComponent(Self.subtitleFileName(subtitle.id))
    }

    static func subtitleFileName(_ id: UUID) -> String { id.uuidString.lowercased() + ".mov" }

    /// Adds the subtitles of `source`, an SRT or WebVTT file, to the video `id`, and shows them from
    /// now on. They are read in whatever encoding they are in, and kept as a subtitle movie in
    /// `Subtitles/`, written under a staging name and given its final name only after the catalog
    /// lists it. Returns the video as saved. A sound file takes no subtitles.
    @discardableResult
    public func addSubtitles(from source: URL, to id: UUID) async throws -> Video {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        guard let video = contents.videos.first(where: { $0.id == id }) else { throw LibraryError.missingVideo }
        guard !video.isAudio else { throw LibraryError.subtitlesNeedAPicture }
        let staged = try await stageSubtitles(from: source)
        // Checked again: the library may have changed while the file was read.
        guard let index = contents.videos.firstIndex(where: { $0.id == id }) else {
            try? FileManager.default.removeItem(at: staged.url)
            throw LibraryError.missingVideo
        }
        var next = contents
        next.videos[index].subtitles.append(staged.subtitle)
        next.videos[index].shownSubtitle = staged.subtitle.id
        do { try commit(next) } catch {
            try? FileManager.default.removeItem(at: staged.url)
            throw error
        }
        try? FileManager.default.moveItem(at: staged.url, to: subtitleURL(for: staged.subtitle))
        return next.videos[index]
    }

    /// Adds subtitle movies another library made, as a transfer brings them (`Transfer`), to the
    /// video `id`: each is copied into `Subtitles/` under an id of its own, with its language and
    /// name, and the one `shown` says is shown. A file that is no subtitle movie is left out.
    /// Returns the video as saved.
    @discardableResult
    public func adoptSubtitles(_ files: [(url: URL, language: String?, name: String, shown: Bool)],
                               to id: UUID) async throws -> Video {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        guard let video = contents.videos.first(where: { $0.id == id }) else { throw LibraryError.missingVideo }
        guard !video.isAudio else { throw LibraryError.subtitlesNeedAPicture }
        try FileManager.default.createDirectory(at: subtitlesDirectory, withIntermediateDirectories: true)
        var staged: [(subtitle: Subtitle, url: URL, shown: Bool)] = []
        for file in files {
            guard await SubtitleMovie.isSubtitleMovie(file.url) else { continue }
            let name = file.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let subtitle = Subtitle(language: file.language, name: name.isEmpty ? "Subtitles" : String(name.prefix(200)))
            let staging = subtitlesDirectory.appendingPathComponent(Self.importingPrefix + Self.subtitleFileName(subtitle.id))
            guard (try? Transfer.clone(file.url, to: staging)) != nil else { continue }
            staged.append((subtitle, staging, file.shown))
        }
        // Checked again: the library may have changed while the files were read.
        guard !staged.isEmpty, let index = contents.videos.firstIndex(where: { $0.id == id }) else {
            for file in staged { try? FileManager.default.removeItem(at: file.url) }
            return contents.videos.first { $0.id == id } ?? video
        }
        var next = contents
        next.videos[index].subtitles.append(contentsOf: staged.map(\.subtitle))
        if let shown = staged.first(where: \.shown) { next.videos[index].shownSubtitle = shown.subtitle.id }
        do { try commit(next) } catch {
            for file in staged { try? FileManager.default.removeItem(at: file.url) }
            throw error
        }
        for file in staged { try? FileManager.default.moveItem(at: file.url, to: subtitleURL(for: file.subtitle)) }
        return next.videos[index]
    }

    /// Sets the video's subtitles to `subtitles`, the ones it has or had, with `shown` the one shown,
    /// as Get Info's removals and Undo and Redo do. A subtitle taken off keeps its file until the
    /// next launch, so Undo can bring it back. Returns the video as saved.
    @discardableResult
    public func setSubtitles(_ subtitles: [Subtitle], shown: UUID?, for id: UUID) throws -> Video {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        guard let index = contents.videos.firstIndex(where: { $0.id == id }) else { throw LibraryError.missingVideo }
        var next = contents
        next.videos[index].subtitles = subtitles
        next.videos[index].shownSubtitle = subtitles.contains { $0.id == shown } ? shown : nil
        try commit(next)
        return next.videos[index]
    }

    /// Remembers the subtitle chosen in the player for the video `id`, or with nil that none is
    /// shown, so the video shows it the next time too. Kept in memory with the playback progress
    /// and written with it. Returns the video, or nil when nothing changed.
    @discardableResult
    public func showSubtitle(_ subtitle: UUID?, for id: UUID) throws -> Video? {
        guard !health.isReadOnly else { return nil }
        guard let index = contents.videos.firstIndex(where: { $0.id == id }) else { throw LibraryError.missingVideo }
        let shown = contents.videos[index].subtitles.contains { $0.id == subtitle } ? subtitle : nil
        guard contents.videos[index].shownSubtitle != shown else { return nil }
        contents.videos[index].shownSubtitle = shown
        hasUnsavedProgress = true
        return contents.videos[index]
    }

    /// Saves the loudness measured for items, in LUFS, in one write. Items no longer in the library
    /// are skipped. Returns the items as saved.
    @discardableResult
    public func setLoudness(_ values: [UUID: Double]) throws -> [Video] {
        guard !health.isReadOnly else { return [] }
        var next = contents
        var changed: [Video] = []
        for index in next.videos.indices {
            guard let value = values[next.videos[index].id].flatMap(Loudness.validated),
                  next.videos[index].loudness != value else { continue }
            next.videos[index].loudness = value
            changed.append(next.videos[index])
        }
        guard !changed.isEmpty else { return [] }
        try commit(next)
        return changed
    }

    // MARK: Folders

    /// Adds an empty folder. Its name is trimmed and must be unique (see `Folder.validatedName`).
    public func createFolder(named name: String, kind: Folder.Kind) throws -> Folder {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        let folder = Folder(name: try Folder.validatedName(name, among: contents.folders), kind: kind)
        var next = contents
        next.folders.append(folder)
        try commit(next)
        return folder
    }

    /// Renames a folder or changes its kind. The name follows the same rules as a new folder's.
    public func updateFolder(_ id: UUID, name: String, kind: Folder.Kind) throws -> Folder {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        guard let index = contents.folders.firstIndex(where: { $0.id == id }) else { throw LibraryError.missingFolder }
        var next = contents
        next.folders[index].name = try Folder.validatedName(name, among: contents.folders, renaming: id)
        next.folders[index].kind = kind
        try commit(next)
        return next.folders[index]
    }

    /// Deletes a folder. Its items become Unfiled; with `deletingItems` they are removed from the
    /// library instead, with their copies, in the same commit.
    public func deleteFolder(_ id: UUID, deletingItems: Bool) throws {
        discard(try deleteFolderKeepingCopies(id, deletingItems: deletingItems).removed)
    }

    /// Deletes a folder as `deleteFolder(_:deletingItems:)` does, but keeps the copies of the items
    /// deleted with it aside for Undo (see `removeKeepingCopies(_:)`), and returns what
    /// `restore(_:)` needs to put it all back.
    public func deleteFolderKeepingCopies(_ id: UUID, deletingItems: Bool) throws -> DeletedFolder {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        guard let folder = contents.folders.first(where: { $0.id == id }) else { throw LibraryError.missingFolder }
        var next = contents
        next.folders.removeAll { $0.id == id }
        if deletingItems {
            let removed = next.videos.filter { $0.folderID == id }
            next.videos.removeAll { $0.folderID == id }
            let places = PlaylistPlace.takeOut(Set(removed.map(\.id)), from: &next.playlists)
            try commit(next, settingAside: removed)
            return DeletedFolder(folder: folder, unfiled: [], removed: RemovedItems(videos: removed, places: places))
        }
        var unfiled = Set<UUID>()
        for index in next.videos.indices where next.videos[index].folderID == id {
            next.videos[index].folderID = nil
            unfiled.insert(next.videos[index].id)
        }
        try commit(next)
        return DeletedFolder(folder: folder, unfiled: unfiled, removed: RemovedItems(videos: []))
    }

    /// Puts a deleted folder back, with the same identity, kind and name (numbered if another
    /// folder has taken the name meanwhile), moves back the items it held that are still Unfiled,
    /// and restores the items deleted with it.
    public func restore(_ deleted: DeletedFolder) throws {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        if !contents.folders.contains(where: { $0.id == deleted.folder.id }) {
            var folder = deleted.folder
            folder.name = Self.repairedName(folder.name, among: contents.folders)
            var next = contents
            next.folders.append(folder)
            for index in next.videos.indices
            where deleted.unfiled.contains(next.videos[index].id) && next.videos[index].folderID == nil {
                next.videos[index].folderID = folder.id
            }
            try commit(next)
        }
        try restore(deleted.removed)
    }

    /// Moves items into a folder, or with nil out of any folder (Unfiled). Nothing moves if one of
    /// them is no longer in the library.
    public func move(_ ids: Set<UUID>, to folderID: UUID?) throws {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        if let folderID, !contents.folders.contains(where: { $0.id == folderID }) { throw LibraryError.missingFolder }
        guard !ids.isEmpty, ids.isSubset(of: Set(contents.videos.map(\.id))) else { throw LibraryError.missingVideo }
        var next = contents
        for index in next.videos.indices where ids.contains(next.videos[index].id) {
            next.videos[index].folderID = folderID
        }
        try commit(next)
    }

    /// Puts each item into its own folder, or Unfiled for nil, as Undo of a move does. Items no
    /// longer in the library are skipped, and an item whose folder is gone becomes Unfiled.
    public func place(_ folders: [UUID: UUID?]) throws {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        var next = contents
        for index in next.videos.indices {
            guard let folder = folders[next.videos[index].id] else { continue }
            next.videos[index].folderID = existingFolder(folder)
        }
        try commit(next)
    }

    /// `id` while that folder is in the library, else nil: the item is Unfiled.
    private func existingFolder(_ id: UUID?) -> UUID? {
        guard let id, contents.folders.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    // MARK: Playlists

    /// Makes a playlist named `name` (see `Playlist.validatedName`) holding `items`: those the
    /// library has, in that order, each once.
    public func createPlaylist(named name: String, items: [UUID] = []) throws -> Playlist {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        let playlist = Playlist(name: try Playlist.validatedName(name, among: contents.playlists), items: listed(items))
        var next = contents
        next.playlists.append(playlist)
        try commit(next)
        return playlist
    }

    /// Renames a playlist. The name follows the same rules as a new playlist's.
    @discardableResult
    public func renamePlaylist(_ id: UUID, to name: String) throws -> Playlist {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        guard let index = contents.playlists.firstIndex(where: { $0.id == id }) else { throw LibraryError.missingPlaylist }
        var next = contents
        next.playlists[index].name = try Playlist.validatedName(name, among: contents.playlists, renaming: id)
        try commit(next)
        return next.playlists[index]
    }

    /// Sets what a playlist holds, as adding, removing and reordering items do, and Undo and Redo:
    /// the items of `items` the library has, in that order, each once. Returns the playlist as saved.
    @discardableResult
    public func setPlaylistItems(_ id: UUID, _ items: [UUID]) throws -> Playlist {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        guard let index = contents.playlists.firstIndex(where: { $0.id == id }) else { throw LibraryError.missingPlaylist }
        let kept = listed(items)
        guard kept != contents.playlists[index].items else { return contents.playlists[index] }
        var next = contents
        next.playlists[index].items = kept
        try commit(next)
        return next.playlists[index]
    }

    /// Deletes a playlist; its items stay in the library. Returns it as it was, for Undo.
    @discardableResult
    public func deletePlaylist(_ id: UUID) throws -> Playlist {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        guard let playlist = contents.playlists.first(where: { $0.id == id }) else { throw LibraryError.missingPlaylist }
        var next = contents
        next.playlists.removeAll { $0.id == id }
        try commit(next)
        return playlist
    }

    /// Puts a deleted playlist back with the same identity, holding its items the library still has;
    /// its name is numbered if another playlist has taken it meanwhile. A playlist that is there
    /// already is left as it is. Returns the playlist as saved.
    @discardableResult
    public func restorePlaylist(_ playlist: Playlist) throws -> Playlist {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        if let existing = contents.playlists.first(where: { $0.id == playlist.id }) { return existing }
        var restored = playlist
        restored.name = Self.repairedPlaylistName(playlist.name, among: contents.playlists)
        restored.items = listed(playlist.items)
        var next = contents
        next.playlists.append(restored)
        try commit(next)
        return restored
    }

    /// The items of `items` the library has, in that order, each once.
    private func listed(_ items: [UUID]) -> [UUID] {
        let ids = Set(contents.videos.map(\.id))
        var seen = Set<UUID>()
        return items.filter { ids.contains($0) && seen.insert($0).inserted }
    }

    // MARK: Recovery

    /// Complete copies in `Media/` that no catalog entry lists. They exist only when a damaged
    /// catalog lost entries; `adopt` adds them back. Always empty for a read-only library.
    public func unlistedMedia() -> [URL] {
        guard !health.isReadOnly else { return [] }
        let listed = Set(contents.videos.map(\.fileName))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: mediaDirectory.path)) ?? []
        return names.sorted()
            .filter { Self.mediaID(fromFileName: $0) != nil && !listed.contains($0) }
            .map { mediaDirectory.appendingPathComponent($0) }
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
    }

    /// Lists an unlisted copy again under `title`, starting from the beginning, Unfiled.
    public func adopt(_ file: URL, duration: Double, title: String) throws -> Video {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        let name = file.lastPathComponent
        let url = mediaDirectory.appendingPathComponent(name)
        guard let id = Self.mediaID(fromFileName: name), !contents.videos.contains(where: { $0.id == id }),
              duration.isFinite, duration > 0 else { throw LibraryError.invalidVideo }
        let bytes = Self.fileSize(url)
        guard bytes > 0 else { throw LibraryError.invalidVideo }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let video = Video(id: id, title: trimmed.isEmpty ? "Recovered video" : String(trimmed.prefix(200)),
                          fileName: name, duration: duration, byteCount: bytes, importedAt: Date(), position: 0)
        var next = contents
        next.videos.append(video)
        try commit(next)
        Self.excludeFromBackup(url)
        return video
    }

    /// Writes `next`, which also writes any playback progress kept in memory.
    private func commit(_ next: Contents) throws {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        try Self.write(next, to: catalogURL)
        contents = next
        hasUnsavedProgress = false
    }

    /// Commits `next` and sets the copies of `removed` aside as `Media/.removing-<id>`, where
    /// `discard(_:)` deletes them or `restore(_:)` takes them back. The copies are moved first and
    /// put back if the catalog can't be written; a launch puts back a copy whose removal was cut off
    /// before the commit, and deletes the copies of items no longer listed, with their artwork and
    /// frames. Only the library's own copies are touched, never an imported original.
    private func commit(_ next: Contents, settingAside removed: [Video]) throws {
        var moved: [(file: URL, staging: URL)] = []
        do {
            for video in removed {
                let file = mediaURL(for: video)
                guard FileManager.default.fileExists(atPath: file.path) else { continue }
                let staging = mediaDirectory.appendingPathComponent(Self.removingPrefix + video.id.uuidString)
                try FileManager.default.moveItem(at: file, to: staging)
                moved.append((file, staging))
            }
            try commit(next)
        } catch {
            for copy in moved { try? FileManager.default.moveItem(at: copy.staging, to: copy.file) }
            throw error
        }
    }

    private static func validatedTitle(_ name: String) throws -> String {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 200 else { throw LibraryError.emptyTitle }
        return title
    }

    /// Puts staged artwork in place once its import is committed. Without one, a re-imported item
    /// keeps the artwork of the item it replaces.
    private func placeArtwork(of staged: StagedImport, replacing previous: URL?) {
        let file = artworkFile(for: staged.id)
        let waiting = stagedArtworkFile(for: staged.id)
        if staged.hasArtwork, FileManager.default.fileExists(atPath: waiting.path) {
            try? FileManager.default.moveItem(at: waiting, to: file)
            if let previous { try? FileManager.default.removeItem(at: previous) }
        } else if let previous {
            try? FileManager.default.moveItem(at: previous, to: file)
        }
        if FileManager.default.fileExists(atPath: file.path) { Self.excludeFromBackup(file) }
    }

    private static func write(_ contents: Contents, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(Catalog(version: catalogVersion, folders: contents.folders, videos: contents.videos,
                                   playlists: contents.playlists))
            .write(to: url, options: .atomic)
    }

    /// Reads as much of a catalog as is usable. A newer version is read but never written back;
    /// an older one is brought up to date.
    private static func decodeCatalog(_ data: Data) -> LoadedCatalog {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(CatalogHeader.self, from: data), header.version >= 1 else {
            return .unreadable
        }
        if header.version > catalogVersion {
            let stored = try? decoder.decode(StoredCatalog.self, from: data)
            return .newer(sanitize(stored?.folders ?? [], stored?.videos ?? [], stored?.playlists ?? []).contents)
        }
        guard let stored = try? decoder.decode(StoredCatalog.self, from: data) else { return .unreadable }
        // Version 1 has no folders: every item loads as Unfiled. Versions before 6 have no playlists.
        let folders = header.version >= 2 ? stored.folders : []
        let playlists = header.version >= 6 ? stored.playlists : []
        var (contents, repairs) = sanitize(folders, stored.videos, playlists)
        if header.version >= 2, stored.foldersUnreadable { repairs.droppedFolders += 1 }
        if header.version >= 6, stored.playlistsUnreadable { repairs.droppedPlaylists += 1 }
        return .current(contents, version: header.version, repairs: repairs)
    }

    /// Keeps every usable entry. An item whose identity, file name, duration or size is wrong is
    /// dropped (its copy stays in `Media/`); an empty title, an impossible position or loudness, a
    /// subtitle listed twice or a shown subtitle it doesn't have is reset, and a channel is trimmed
    /// (an empty one dropped). A folder that can't be read is dropped, and a name that is empty, too
    /// long or already taken is changed. An item whose folder isn't listed becomes Unfiled. A
    /// playlist that can't be read is dropped, its name is put right as a folder's is, and it keeps
    /// only the items the library has, each once.
    private static func sanitize(_ storedFolders: [Lossy<Folder>], _ entries: [Lossy<Video>],
                                 _ storedPlaylists: [Lossy<Playlist>] = []) -> (contents: Contents, repairs: LibraryHealth) {
        var repairs = LibraryHealth()
        var folders: [Folder] = []
        for entry in storedFolders {
            guard var folder = entry.value, !folders.contains(where: { $0.id == folder.id }) else {
                repairs.droppedFolders += 1
                continue
            }
            let name = repairedName(folder.name, among: folders)
            if name != folder.name {
                folder.name = name
                repairs.renamedFolders += 1
            }
            folders.append(folder)
        }
        let folderIDs = Set(folders.map(\.id))
        var videos: [Video] = []
        var ids = Set<UUID>()
        for entry in entries {
            guard var video = entry.value, mediaID(fromFileName: video.fileName) == video.id,
                  video.duration.isFinite, video.duration > 0, video.byteCount > 0,
                  ids.insert(video.id).inserted else { repairs.droppedEntries += 1; continue }
            var fixed = false
            if video.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                video.title = "Untitled video"
                fixed = true
            }
            if !video.position.isFinite || video.position < 0 || video.position > video.duration {
                video.position = 0
                fixed = true
            }
            if let source = video.sourceURL, !["https", "http"].contains(source.scheme?.lowercased() ?? "") {
                video.sourceURL = nil
                fixed = true
            }
            if let channel = video.channel, cleanedChannel(channel) != channel {
                video.channel = cleanedChannel(channel)
                fixed = true
            }
            if let loudness = video.loudness, Loudness.validated(loudness) == nil {
                video.loudness = nil
                fixed = true
            }
            var subtitleIDs = Set<UUID>()
            let subtitles = video.subtitles.filter { subtitleIDs.insert($0.id).inserted }
            if subtitles.count != video.subtitles.count {
                video.subtitles = subtitles
                fixed = true
            }
            if let shown = video.shownSubtitle, !subtitleIDs.contains(shown) {
                video.shownSubtitle = nil
                fixed = true
            }
            if fixed { repairs.repairedEntries += 1 }
            if let folder = video.folderID, !folderIDs.contains(folder) {
                video.folderID = nil
                repairs.unfiledEntries += 1
            }
            videos.append(video)
        }
        var playlists: [Playlist] = []
        for entry in storedPlaylists {
            guard var playlist = entry.value, !playlists.contains(where: { $0.id == playlist.id }) else {
                repairs.droppedPlaylists += 1
                continue
            }
            let name = repairedPlaylistName(playlist.name, among: playlists)
            var seen = Set<UUID>()
            let items = playlist.items.filter { ids.contains($0) && seen.insert($0).inserted }
            if name != playlist.name || items != playlist.items {
                playlist.name = name
                playlist.items = items
                repairs.repairedPlaylists += 1
            }
            playlists.append(playlist)
        }
        return (Contents(folders: folders, videos: videos, playlists: playlists), repairs)
    }

    /// A name `Playlist.validatedName` accepts among `playlists`, as close to `name` as possible:
    /// trimmed and shortened, "Untitled playlist" if empty, and numbered if taken.
    private static func repairedPlaylistName(_ name: String, among playlists: [Playlist]) -> String {
        func shortened(_ text: String, by count: Int = 0) -> String {
            String(text.prefix(Playlist.maximumNameLength - count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var base = shortened(name.trimmingCharacters(in: .whitespacesAndNewlines))
        if base.isEmpty { base = "Untitled playlist" }
        var candidate = base
        var number = 2
        while (try? Playlist.validatedName(candidate, among: playlists)) != candidate {
            let suffix = " \(number)"
            candidate = shortened(base, by: suffix.count) + suffix
            number += 1
        }
        return candidate
    }

    /// A name `Folder.validatedName` accepts among `folders`, as close to `name` as possible:
    /// trimmed and shortened, "Untitled folder" if empty, and numbered if taken.
    private static func repairedName(_ name: String, among folders: [Folder]) -> String {
        func shortened(_ text: String, by count: Int = 0) -> String {
            String(text.prefix(Folder.maximumNameLength - count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var base = shortened(name.trimmingCharacters(in: .whitespacesAndNewlines))
        if base.isEmpty { base = "Untitled folder" }
        var candidate = base
        var number = 2
        while (try? Folder.validatedName(candidate, among: folders)) != candidate {
            let suffix = " \(number)"
            candidate = shortened(base, by: suffix.count) + suffix
            number += 1
        }
        return candidate
    }

    /// Gives a library from before folders its first two: Videos, with every item in it, and an
    /// empty Music folder to drag music videos into. A sound file goes into Music, though no
    /// library from before folders can hold one. Returns them.
    private static func fileIntoFirstFolders(_ contents: inout Contents) -> [Folder] {
        let music = Folder(name: "Music", kind: .music)
        let videos = Folder(name: "Videos", kind: .video)
        contents.folders = [music, videos]
        for index in contents.videos.indices {
            contents.videos[index].folderID = contents.videos[index].isAudio ? music.id : videos.id
        }
        return [music, videos]
    }

    /// Keeps the original catalog next to `library.json` before it is moved aside or rewritten.
    private static func preserve(_ catalog: URL, in directory: URL, as prefix: String, moving: Bool) throws -> URL {
        let stamp = Int(Date().timeIntervalSince1970)
        let destination = directory.appendingPathComponent(
            "\(prefix)-\(stamp)-\(UUID().uuidString.prefix(8).lowercased()).json")
        if moving {
            try FileManager.default.moveItem(at: catalog, to: destination)
        } else {
            try FileManager.default.copyItem(at: catalog, to: destination)
        }
        return destination
    }

    private nonisolated func artworkFile(for id: UUID) -> URL {
        artworkDirectory.appendingPathComponent(Self.artworkName(id))
    }

    private nonisolated func stagedArtworkFile(for id: UUID) -> URL {
        artworkDirectory.appendingPathComponent(Self.importingPrefix + Self.artworkName(id))
    }

    static func artworkName(_ id: UUID) -> String { id.uuidString.lowercased() + ".jpg" }

    /// The id in an artwork file name Trice writes: `<lowercase uuid>.jpg`.
    static func artworkID(fromFileName name: String) -> UUID? {
        guard name.hasSuffix(".jpg") else { return nil }
        let stem = String(name.dropLast(4))
        guard let id = UUID(uuidString: stem), id.uuidString.lowercased() == stem else { return nil }
        return id
    }

    /// Whether `url` is a regular file of up to `maximumArtworkBytes` that starts as a JPEG does.
    static func isArtwork(_ url: URL) -> Bool {
        let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true, let size = values?.fileSize, size > 3, size <= maximumArtworkBytes,
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 3)) == Data([0xFF, 0xD8, 0xFF])
    }

    /// Copies artwork to `destination` for the commit, kept out of backups. False, with nothing
    /// written, when it isn't artwork or can't be copied.
    private static func stageArtwork(_ source: URL, at destination: URL) -> Bool {
        guard source.isFileURL, isArtwork(source) else { return false }
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.copyItem(at: source, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            return false
        }
        excludeFromBackup(destination)
        return true
    }

    /// A channel name as it is kept: trimmed and up to 200 characters, or nil when empty.
    static func cleanedChannel(_ name: String?) -> String? {
        guard let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(200))
    }

    private nonisolated func isOwnStaging(_ staged: StagedImport) -> Bool {
        Self.mediaID(fromFileName: staged.fileName) == staged.id
            && staged.url.standardizedFileURL.path
                == mediaDirectory.appendingPathComponent(Self.importingPrefix + staged.fileName).standardizedFileURL.path
    }

    /// Restores a removal interrupted before its catalog commit, and completes an import whose
    /// catalog entry was written before its copy, or its artwork, was renamed.
    private static func finishInterruptedWork(for videos: [Video], in media: URL, artwork: URL) {
        let fileManager = FileManager.default
        for video in videos {
            let picture = artwork.appendingPathComponent(artworkName(video.id))
            let stagedPicture = artwork.appendingPathComponent(importingPrefix + artworkName(video.id))
            if !fileManager.fileExists(atPath: picture.path), fileManager.fileExists(atPath: stagedPicture.path) {
                try? fileManager.moveItem(at: stagedPicture, to: picture)
            }
            let destination = media.appendingPathComponent(video.fileName)
            guard !fileManager.fileExists(atPath: destination.path) else { continue }
            let removing = media.appendingPathComponent(removingPrefix + video.id.uuidString)
            let importing = media.appendingPathComponent(importingPrefix + video.fileName)
            if fileManager.fileExists(atPath: removing.path) {
                try? fileManager.moveItem(at: removing, to: destination)
            } else if fileManager.fileExists(atPath: importing.path) {
                try? fileManager.moveItem(at: importing, to: destination)
            }
        }
    }

    /// Deletes what interrupted work left in `Media/`: copies whose import was never committed
    /// (or was already completed) and copies whose removal was committed. Only names this library
    /// writes are considered, and only directly inside `Media/`. Final copies (`<uuid>.<ext>`) are
    /// never deleted here: a copy gets its final name only after its catalog entry is written, so
    /// an unlisted final copy means the catalog lost its entry and it may be the only copy left.
    private static func sweep(_ media: URL, listing videos: [Video]) {
        let fileManager = FileManager.default
        let listedNames = Set(videos.map(\.fileName))
        guard let names = try? fileManager.contentsOfDirectory(atPath: media.path) else { return }
        for name in names {
            let leftover: Bool
            if name.hasPrefix(importingPrefix) {
                let finalName = String(name.dropFirst(importingPrefix.count))
                guard mediaID(fromFileName: finalName) != nil else { continue }
                leftover = !listedNames.contains(finalName)
                    || fileManager.fileExists(atPath: media.appendingPathComponent(finalName).path)
            } else if name.hasPrefix(removingPrefix) {
                let idText = String(name.dropFirst(removingPrefix.count))
                guard let id = UUID(uuidString: idText), id.uuidString == idText else { continue }
                if let video = videos.first(where: { $0.id == id }) {
                    // Still listed: the copy was put back already, so this one is a duplicate.
                    leftover = fileManager.fileExists(atPath: media.appendingPathComponent(video.fileName).path)
                } else {
                    leftover = true
                }
            } else {
                continue
            }
            let url = media.appendingPathComponent(name)
            guard leftover, (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            try? fileManager.removeItem(at: url)
        }
    }

    /// Deletes artwork nothing needs any more: staged artwork whose import was never committed (or
    /// was already completed), and the artwork of items no longer listed. Artwork stays while its
    /// item's copy is still in `Media/`, as that copy can be adopted back. Only names this library
    /// writes are considered, and only directly inside `Artwork/`.
    private static func sweepArtwork(_ artwork: URL, media: URL, listing videos: [Video]) {
        let fileManager = FileManager.default
        let listed = Set(videos.map(\.id))
        guard let names = try? fileManager.contentsOfDirectory(atPath: artwork.path) else { return }
        let copies = Set(((try? fileManager.contentsOfDirectory(atPath: media.path)) ?? []).compactMap(mediaID(fromFileName:)))
        for name in names {
            let leftover: Bool
            if name.hasPrefix(importingPrefix) {
                let finalName = String(name.dropFirst(importingPrefix.count))
                guard let id = artworkID(fromFileName: finalName) else { continue }
                leftover = !listed.contains(id) || fileManager.fileExists(atPath: artwork.appendingPathComponent(finalName).path)
            } else if let id = artworkID(fromFileName: name) {
                leftover = !listed.contains(id) && !copies.contains(id)
            } else {
                continue
            }
            let url = artwork.appendingPathComponent(name)
            guard leftover, (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            try? fileManager.removeItem(at: url)
        }
    }

    /// Deletes the subtitle movies nothing lists at launch, those of items removed and of subtitles
    /// taken off, and staged ones an interruption left. Only names this library writes are
    /// considered, directly inside `Subtitles/`.
    static func sweepSubtitles(_ subtitles: URL, listing videos: [Video]) {
        let fileManager = FileManager.default
        let listed = Set(videos.flatMap(\.subtitles).map(\.id))
        guard let names = try? fileManager.contentsOfDirectory(atPath: subtitles.path) else { return }
        for name in names {
            let leftover: Bool
            if name.hasPrefix(importingPrefix) {
                leftover = name.hasSuffix(".mov") || name.hasSuffix(".vtt")
            } else if name.hasSuffix(".mov"), let id = UUID(uuidString: String(name.dropLast(4))),
                      subtitleFileName(id) == name {
                leftover = !listed.contains(id)
            } else {
                continue
            }
            let url = subtitles.appendingPathComponent(name)
            guard leftover, (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            try? fileManager.removeItem(at: url)
        }
    }

    /// The id encoded in a media file name Trice writes: `<lowercase uuid>.<extension>`, with one of
    /// `mediaExtensions`.
    static func mediaID(fromFileName name: String) -> UUID? {
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        guard mediaExtensions.contains(ext), let id = UUID(uuidString: stem),
              id.uuidString.lowercased() == stem else { return nil }
        return id
    }

    static func fileSize(_ url: URL) -> Int64 {
        // A fresh URL, so no cached resource value from before the file existed is used.
        Int64((try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }

    /// Keeps `url` out of iCloud and computer backups, and returns whether it is.
    @discardableResult
    static func excludeFromBackup(_ url: URL) -> Bool { setBackupFlag(url) != .failed }

    enum BackupFlag { case alreadySet, set, failed }

    /// Sets the flag that keeps `url` out of backups, only where it is missing: setting it reaches
    /// the backup service each time, and a launch that set it again on every copy of a library of
    /// 14 items posted about 20,000 notifications a second.
    static func setBackupFlag(_ url: URL) -> BackupFlag {
        if isExcludedFromBackup(url) { return .alreadySet }
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        return (try? url.setResourceValues(values)) != nil ? .set : .failed
    }

    /// Whether `url` is already kept out of backups, read from the file itself. On the Mac that is
    /// Time Machine's exclusion attribute, which `isExcludedFromBackup` writes: inside the App
    /// Sandbox the resource value asks Time Machine's service instead, which can be slow or say
    /// no while the attribute is set.
    static func isExcludedFromBackup(_ url: URL) -> Bool {
        #if os(macOS)
        return getxattr(url.path, "com.apple.metadata:com_apple_backup_excludeItem", nil, 0, 0, 0) > 0
        #else
        let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.isExcludedFromBackupKey])
        return values?.isExcludedFromBackup == true
        #endif
    }

    static func importantCapacity(_ url: URL) throws -> Int64? {
        try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }

    /// Runs `body` while holding coordinated read access, which makes file providers such as
    /// iCloud Drive download the file first. `body` runs on a background queue.
    private static func coordinatedRead<T: Sendable>(_ url: URL, control: CopyControl,
                                                     _ body: @escaping @Sendable (URL) throws -> T) async throws -> T {
        let coordinator = NSFileCoordinator()
        control.whenCancelled { coordinator.cancel() }
        // Read only inside the coordinated block. Older SDKs do not mark the intent Sendable.
        let intent = Unchecked(NSFileAccessIntent.readingIntent(with: url, options: [.withoutChanges]))
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return try await withCheckedThrowingContinuation { continuation in
            coordinator.coordinate(with: [intent.value], queue: queue) { error in
                if let error { continuation.resume(throwing: error); return }
                continuation.resume(with: Result { try body(intent.value.url) })
            }
        }
    }

    private static func copy(_ source: URL, to destination: URL, control: CopyControl, options: Options) throws -> Int64 {
        try control.checkCancellation()
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize.map(Int64.init), size > 0 else {
            throw LibraryError.invalidVideo
        }
        control.setTotal(size)
        if !(options.allowsCloning && clone(source, to: destination)) {
            // Only a real copy needs space: check before writing anything.
            if let available = try? options.availableCapacity(destination.deletingLastPathComponent()),
               available < size + options.spaceMargin {
                throw LibraryError.notEnoughSpace(needed: size, available: available)
            }
            try copyData(source, to: destination, control: control)
        }
        // A clone keeps the source's permissions; the library must be able to change its copy.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: destination.path)
        guard excludeFromBackup(destination) else { throw CocoaError(.fileWriteUnknown) }
        let copied = fileSize(destination)
        guard copied == size else { throw CocoaError(.fileWriteUnknown) }
        control.report(copied)
        return copied
    }

    private static func clone(_ source: URL, to destination: URL) -> Bool {
        if copyfile(source.path, destination.path, nil, copyfile_flags_t(COPYFILE_CLONE_FORCE)) == 0 { return true }
        try? FileManager.default.removeItem(at: destination)
        return false
    }

    private static func copyData(_ source: URL, to destination: URL, control: CopyControl) throws {
        guard let state = copyfile_state_alloc() else { throw CocoaError(.fileWriteUnknown) }
        defer { copyfile_state_free(state) }
        let callback: copyfile_callback_t = { what, stage, state, _, _, context in
            guard let context else { return COPYFILE_CONTINUE }
            let control = Unmanaged<CopyControl>.fromOpaque(context).takeUnretainedValue()
            if control.isCancelled { return COPYFILE_QUIT }
            if what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS {
                var copied: off_t = 0
                if copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied) == 0 { control.report(Int64(copied)) }
            }
            return COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(control).toOpaque())
        let result = withExtendedLifetime(control) {
            copyfile(source.path, destination.path, state, copyfile_flags_t(COPYFILE_DATA | COPYFILE_EXCL))
        }
        guard result == 0 else {
            let code = errno
            try control.checkCancellation()
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

}

/// Carries a value whose SDK lacks a Sendable annotation into a closure that only reads it.
private struct Unchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// Shared between an import's task, its coordinated read and the `copyfile` callback.
final class CopyControl: @unchecked Sendable {
    private let lock = NSLock()
    private let progress: @Sendable (Double) -> Void
    private var cancelled = false
    private var cancelHandlers: [() -> Void] = []
    private var total: Int64 = 0
    private var reported = -1.0

    init(progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }

    var isCancelled: Bool { lock.withLock { cancelled } }

    func checkCancellation() throws { if isCancelled { throw CancellationError() } }

    func cancel() {
        let handlers: [() -> Void] = lock.withLock {
            guard !cancelled else { return [] }
            cancelled = true
            defer { cancelHandlers = [] }
            return cancelHandlers
        }
        handlers.forEach { $0() }
    }

    /// Runs `handler` on cancellation, or right away if the import was already cancelled.
    func whenCancelled(_ handler: @escaping () -> Void) {
        let runNow: Bool = lock.withLock {
            if cancelled { return true }
            cancelHandlers.append(handler)
            return false
        }
        if runNow { handler() }
    }

    func setTotal(_ bytes: Int64) { lock.withLock { total = bytes } }

    /// Reports the copied fraction in steps of at least one percent.
    func report(_ copied: Int64) {
        let fraction: Double? = lock.withLock {
            guard total > 0 else { return nil }
            let value = min(1, Double(copied) / Double(total))
            guard value > reported, value >= 1 || value - reported >= 0.01 else { return nil }
            reported = value
            return value
        }
        if let fraction { progress(fraction) }
    }
}
