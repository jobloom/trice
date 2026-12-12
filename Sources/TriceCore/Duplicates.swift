import Foundation

extension Video {
    /// The YouTube video a download came from, read from its source; nil for an imported file.
    public var youTubeVideoID: String? {
        guard let sourceURL else { return nil }
        return YouTubeLink(sourceURL.absoluteString)?.videoID
    }
}

/// Finds what the library holds already, so that adding it again asks first: a YouTube video
/// downloaded before, or a file imported before.
public enum LibraryDuplicates {
    /// The items downloaded from the YouTube video `videoID`, newest first.
    public static func downloads(of videoID: String, in videos: [Video]) -> [Video] {
        videos.filter { $0.youTubeVideoID == videoID }.sorted { $0.importedAt > $1.importedAt }
    }

    /// The items that are the file at `file` already: of the same size, and with the file's name as
    /// their title or the same content as their copy. Renaming an item in Trice keeps it a match.
    ///
    /// `copy` gives an item's copy in the library, nil when it isn't on this device. Only a file that
    /// is on this device is read, a few small parts of it: one in iCloud Drive that isn't downloaded
    /// is matched by its name and size alone.
    public static func imports(of file: URL, in videos: [Video], copy: (Video) -> URL?) -> [Video] {
        let values = try? file.resourceValues(forKeys: [.fileSizeKey, .ubiquitousItemDownloadingStatusKey])
        guard let size = values?.fileSize, size > 0 else { return [] }
        let sameSize = videos.filter { $0.byteCount == Int64(size) }
        guard !sameSize.isEmpty else { return [] }
        let name = file.deletingPathExtension().lastPathComponent
        let isLocal = values?.ubiquitousItemDownloadingStatus.map { $0 == .current } ?? true
        return sameSize.filter { video in
            if sameName(video.title, name) { return true }
            guard isLocal, let copy = copy(video), FileManager.default.fileExists(atPath: copy.path) else { return false }
            return sameContent(file, copy, size: Int64(size))
        }
    }

    /// Names as the import gives them to items: the file's name without its extension, compared
    /// ignoring case and the spaces around it.
    static func sameName(_ title: String, _ fileName: String) -> Bool {
        let name = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && title.trimmingCharacters(in: .whitespacesAndNewlines)
            .compare(String(name.prefix(200)), options: [.caseInsensitive]) == .orderedSame
    }

    /// How much of each part `sameContent` compares.
    static let sampleBytes = 64 * 1024

    /// Whether two files of `size` bytes have the same beginning, middle and end: enough to tell a
    /// copy of a media file from another file of the same size, without reading gigabytes.
    static func sameContent(_ lhs: URL, _ rhs: URL, size: Int64) -> Bool {
        guard let first = try? FileHandle(forReadingFrom: lhs), let second = try? FileHandle(forReadingFrom: rhs) else {
            return false
        }
        defer {
            try? first.close()
            try? second.close()
        }
        let sample = Int64(sampleBytes)
        let offsets = size <= 3 * sample ? [Int64(0)] : [0, size / 2 - sample / 2, size - sample]
        let length = size <= 3 * sample ? Int(size) : sampleBytes
        for offset in offsets {
            do {
                try first.seek(toOffset: UInt64(offset))
                try second.seek(toOffset: UInt64(offset))
                let one = try first.read(upToCount: length)
                let two = try second.read(upToCount: length)
                guard let one, one.count == length, one == two else { return false }
            } catch {
                return false
            }
        }
        return true
    }
}
