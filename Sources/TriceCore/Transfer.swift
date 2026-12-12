import Foundation

/// Items of the library packed to go to another device (#9, P2-12): a Trice transfer, a package
/// such as "Films.trice" that Trice on an iPhone, iPad or Mac opens to import its items. AirDrop and
/// Files carry it as one document, as they carry a GarageBand project; both apps declare its type,
/// `com.jobloom.trice.transfer`, so AirDrop opens it in Trice and Finder opens it with Trice.
///
/// Inside, `Contents.json` lists the items with what Trice knows of each: its title, artist or
/// channel, YouTube link, folder and the folder's kind, loudness, a video's place and the date it
/// was watched, its subtitles and its artwork. Their files are in `Media/`, `Artwork/` and
/// `Subtitles/`, named after the items. On the same volume each file is an APFS clone of the
/// library's own, so a transfer is packed at once and takes no space until one of them changes.
public struct Transfer: Codable, Equatable, Sendable {
    /// The type both apps declare for a transfer.
    public static let typeIdentifier = "com.jobloom.trice.transfer"
    public static let fileExtension = "trice"
    static let manifestName = "Contents.json"
    /// The format this version writes and reads; a newer one can't be read.
    public static let currentVersion = 1
    /// A manifest is a list of names: far smaller than this.
    static let maximumManifestBytes = 8 * 1024 * 1024

    /// One item, as the device it came from had it. Paths are inside the package.
    public struct Item: Codable, Equatable, Sendable {
        public var media: String
        public var title: String
        public var artist: String?
        public var source: URL?
        /// Its folder: the receiving library files the item into its folder of that name, or makes
        /// one of that kind. Nil for an item in no folder, which stays Unfiled.
        public var folder: FolderInfo?
        public var artwork: String?
        public var loudness: Double?
        /// Where a video was; nil for music and a video not started.
        public var position: Double?
        public var watchedAt: Date?
        public var subtitles: [SubtitleInfo] = []
    }

    public struct FolderInfo: Codable, Equatable, Sendable {
        public var name: String
        public var kind: Folder.Kind
    }

    /// A video's own subtitles, as a subtitle movie.
    public struct SubtitleInfo: Codable, Equatable, Sendable {
        public var file: String
        public var language: String?
        public var name: String
        /// The video showed it.
        public var shown: Bool
    }

    public var version: Int
    public var items: [Item]

    /// Whether `url` names a transfer, by its extension.
    public static func isTransfer(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased() == fileExtension
    }

    // MARK: Packing

    /// An item to pack: what the library knows of it and where its files are.
    public struct Source: Sendable {
        public var video: Video
        public var media: URL
        public var folder: Folder?
        public var artwork: URL?
        public var subtitles: [(subtitle: Subtitle, url: URL)]

        public init(video: Video, media: URL, folder: Folder?, artwork: URL?, subtitles: [(subtitle: Subtitle, url: URL)]) {
            self.video = video
            self.media = media
            self.folder = folder
            self.artwork = artwork
            self.subtitles = subtitles
        }
    }

    /// Packs `sources` as "`name`.trice" in `directory`, which must exist, and returns the package.
    /// Each file is cloned where the volume allows, and copied where it doesn't. An item whose copy
    /// isn't there is left out; with none left, nothing is written.
    public static func write(_ sources: [Source], named name: String, in directory: URL) throws -> URL {
        let present = sources.filter { FileManager.default.fileExists(atPath: $0.media.path) }
        guard !present.isEmpty else { throw TransferError.nothingToSend }
        let package = uniqueURL(for: fileName(name, fallback: "Trice items"), extension: fileExtension, in: directory)
        let fileManager = FileManager.default
        do {
            for folder in ["Media", "Artwork", "Subtitles"] {
                try fileManager.createDirectory(at: package.appendingPathComponent(folder, isDirectory: true),
                                                withIntermediateDirectories: true)
            }
            var stems = Set<String>()
            var items: [Item] = []
            for source in present {
                let video = source.video
                let stem = uniqueStem(fileName(video.title, fallback: "Item"), among: &stems)
                let ext = video.fileName.split(separator: ".").last.map { String($0).lowercased() } ?? "mp4"
                let media = "Media/\(stem).\(ext)"
                try clone(source.media, to: package.appendingPathComponent(media))
                var item = Item(media: media, title: video.title, artist: video.channel, source: video.sourceURL,
                                folder: source.folder.map { FolderInfo(name: $0.name, kind: $0.kind) },
                                loudness: video.loudness, watchedAt: video.watchedAt)
                let kind = video.playbackKind(among: source.folder.map { [$0] } ?? [])
                if kind == .video, video.position > 0 { item.position = video.position }
                if let artwork = source.artwork, fileManager.fileExists(atPath: artwork.path) {
                    let path = "Artwork/\(stem).jpg"
                    if (try? clone(artwork, to: package.appendingPathComponent(path))) != nil { item.artwork = path }
                }
                for (index, subtitle) in source.subtitles.enumerated() where fileManager.fileExists(atPath: subtitle.url.path) {
                    let path = "Subtitles/\(stem) \(index + 1).mov"
                    guard (try? clone(subtitle.url, to: package.appendingPathComponent(path))) != nil else { continue }
                    item.subtitles.append(SubtitleInfo(file: path, language: subtitle.subtitle.language,
                                                       name: subtitle.subtitle.name,
                                                       shown: video.shownSubtitle == subtitle.subtitle.id))
                }
                items.append(item)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(Transfer(version: currentVersion, items: items))
                .write(to: package.appendingPathComponent(manifestName), options: .atomic)
            return package
        } catch {
            try? fileManager.removeItem(at: package)
            throw error
        }
    }

    /// A name a file can have on every device: without slashes, colons or control characters, not
    /// hidden, and not too long.
    public static func fileName(_ title: String, fallback: String) -> String {
        let cleaned = String(title.unicodeScalars.map { scalar -> Character in
            if scalar == "/" || scalar == ":" || scalar == "\\" || CharacterSet.controlCharacters.contains(scalar) { return "-" }
            return Character(scalar)
        })
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return trimmed.isEmpty ? fallback : String(trimmed.prefix(80)).trimmingCharacters(in: .whitespaces)
    }

    private static func uniqueStem(_ stem: String, among used: inout Set<String>) -> String {
        var candidate = stem
        var number = 2
        while used.contains(candidate.lowercased()) {
            candidate = "\(stem) \(number)"
            number += 1
        }
        used.insert(candidate.lowercased())
        return candidate
    }

    private static func uniqueURL(for name: String, extension ext: String, in directory: URL) -> URL {
        var url = directory.appendingPathComponent(name).appendingPathExtension(ext)
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("\(name) \(number)").appendingPathExtension(ext)
            number += 1
        }
        return url
    }

    /// An APFS clone where the volume allows, else a copy.
    public static func clone(_ source: URL, to destination: URL) throws {
        if copyfile(source.path, destination.path, nil, copyfile_flags_t(COPYFILE_CLONE)) != 0 {
            let code = errno
            try? FileManager.default.removeItem(at: destination)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    // MARK: Opening

    /// An item of an opened transfer, with its files as URLs inside the package.
    public struct Resolved: Sendable {
        public let item: Item
        public let media: URL
        public let artwork: URL?
        public let subtitles: [(info: SubtitleInfo, url: URL)]
    }

    /// A transfer as `open(_:)` found it: its items, and how many it left out.
    public struct Opened: Sendable {
        public let items: [Resolved]
        /// Items whose media file is missing, outside the package or of a type Trice doesn't
        /// import.
        public let skipped: Int
    }

    /// Reads the transfer at `package`. Only files inside the package are used: a path that leaves
    /// it, a link or anything but a regular file is left out, and so is the item when it is its
    /// media; so is media of a type Trice doesn't import.
    public static func open(_ package: URL) throws -> Opened {
        let manifest = package.appendingPathComponent(manifestName)
        let size = (try? manifest.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size > 0, size <= maximumManifestBytes, let data = try? Data(contentsOf: manifest) else {
            throw TransferError.unreadable
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let header = try? decoder.decode(Header.self, from: data) else { throw TransferError.unreadable }
        guard header.version <= currentVersion else { throw TransferError.newerVersion }
        guard let transfer = try? decoder.decode(Lenient.self, from: data) else { throw TransferError.unreadable }
        let root = package.resolvingSymlinksInPath().standardizedFileURL
        var resolved: [Resolved] = []
        var skipped = transfer.unreadable
        for var item in transfer.items {
            // Only a web page can be where an item came from.
            if let scheme = item.source?.scheme?.lowercased(), scheme != "https", scheme != "http" { item.source = nil }
            guard let media = file(item.media, in: root),
                  VideoLibrary.mediaExtensions.contains(media.pathExtension.lowercased()),
                  !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                skipped += 1
                continue
            }
            let artwork = item.artwork.flatMap { file($0, in: root) }
            let subtitles = item.subtitles.compactMap { info in file(info.file, in: root).map { (info: info, url: $0) } }
            resolved.append(Resolved(item: item, media: media, artwork: artwork, subtitles: subtitles))
        }
        guard !resolved.isEmpty else { throw TransferError.nothingToImport }
        return Opened(items: resolved, skipped: skipped)
    }

    /// A regular file at `path` inside `root`, or nil.
    private static func file(_ path: String, in root: URL) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.hasPrefix("/"), (1...2).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        let url = root.appendingPathComponent(path)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root.path + "/") else { return nil }
        return url
    }

    private struct Header: Decodable { let version: Int }

    /// The manifest, read item by item: an item that can't be read is left out on its own.
    private struct Lenient: Decodable {
        let items: [Item]
        let unreadable: Int

        private enum CodingKeys: String, CodingKey { case items }

        init(from decoder: any Decoder) throws {
            let list = try decoder.container(keyedBy: CodingKeys.self).decode([Lossy].self, forKey: .items)
            items = list.compactMap(\.item)
            unreadable = list.count - items.count
        }

        private struct Lossy: Decodable {
            let item: Item?
            init(from decoder: any Decoder) throws { item = try? Item(from: decoder) }
        }
    }
}

public enum TransferError: LocalizedError, Equatable {
    case nothingToSend, unreadable, newerVersion, nothingToImport

    public var errorDescription: String? {
        switch self {
        case .nothingToSend: "There is nothing to send: the copies of these items aren't on this device."
        case .unreadable: "This Trice transfer can't be read. It may be damaged or incomplete; send it again."
        case .newerVersion: "This transfer was made by a newer version of Trice. Update Trice to import it."
        case .nothingToImport: "This Trice transfer holds nothing Trice can import."
        }
    }
}
