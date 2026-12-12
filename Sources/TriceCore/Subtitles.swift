import AVFoundation
import Foundation
import NaturalLanguage

/// A subtitle file added to a video. The library keeps it as a small movie with one text track,
/// `Subtitles/<id>.mov`, which playback lays over the video so that the player's own subtitle menu
/// lists it next to any subtitles the video has itself.
public struct Subtitle: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    /// The language, as a BCP 47 tag such as "en" or "pt-BR"; nil when it is unknown.
    public var language: String?
    /// The name of the file it was added from, without the extension, such as "Film.en".
    public var name: String
    public let addedAt: Date

    public init(id: UUID = UUID(), language: String?, name: String, addedAt: Date = Date()) {
        self.id = id
        self.language = language
        self.name = name
        self.addedAt = addedAt
    }

    /// What the lists and Get Info call it: its language, such as "English", or its file's name.
    public var title: String {
        language.flatMap { Locale.current.localizedString(forIdentifier: $0) } ?? name
    }
}

/// One cue of a subtitle file: when it shows and what it says.
public struct SubtitleCue: Equatable, Sendable {
    public var start: Double
    public var end: Double
    /// The text as WebVTT cue text: tags such as `<i>` kept, `&` and `<` escaped.
    public var text: String
    /// WebVTT cue settings, such as "line:0 position:50%"; empty for SRT.
    public var settings: String

    public init(start: Double, end: Double, text: String, settings: String = "") {
        self.start = start
        self.end = end
        self.text = text
        self.settings = settings
    }
}

/// Reading SRT and WebVTT files: their text in whatever encoding they use, their cues, and the
/// language their name or text is in.
public enum SubtitleFile {
    /// The file name extensions of the subtitle files Trice adds.
    public static let extensions: Set<String> = ["srt", "vtt"]
    /// Subtitle files are small; anything larger is not one.
    static let maximumBytes = 10 * 1024 * 1024

    public static func isSubtitle(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    /// The cues of a subtitle file's `data`, in order. Throws `LibraryError.invalidSubtitles` when
    /// its text can't be read or holds no cue.
    public static func cues(in data: Data) throws -> [SubtitleCue] {
        guard data.count <= maximumBytes, let text = decodeText(data) else { throw LibraryError.invalidSubtitles }
        let cues = parse(text)
        guard !cues.isEmpty else { throw LibraryError.invalidSubtitles }
        return cues
    }

    // MARK: Text

    /// The text of `data`: UTF-8, or UTF-16 with a byte-order mark, or else the older encoding it
    /// most likely uses, as subtitles from Windows often do (Windows-1251 for Cyrillic,
    /// Windows-1252 for Western languages).
    public static func decodeText(_ data: Data) -> String? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(data: data.dropFirst(3), encoding: .utf8) }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) }
        if let text = String(data: data, encoding: .utf8) { return text }
        // Single-byte encodings read any bytes, so the words decide: Cyrillic in Windows-1251 makes
        // whole words of Cyrillic letters, where Western text read that way mixes them into Latin
        // words ("trиs" for "très").
        if let cyrillic = String(data: data, encoding: .windowsCP1251), isCyrillicText(cyrillic) { return cyrillic }
        var converted: NSString?
        var lossy = ObjCBool(false)
        let detected = NSString.stringEncoding(for: data, encodingOptions: [
            .suggestedEncodingsKey: [String.Encoding.windowsCP1252.rawValue, String.Encoding.windowsCP1250.rawValue,
                                     String.Encoding.windowsCP1254.rawValue],
            .allowLossyKey: false,
        ], convertedString: &converted, usedLossyConversion: &lossy)
        if detected != 0, let converted, !lossy.boolValue { return converted as String }
        return String(data: data, encoding: .windowsCP1252)
    }

    /// Whether `text` reads as Cyrillic: words of two or more Cyrillic letters, and few words that
    /// mix Cyrillic and Latin letters.
    static func isCyrillicText(_ text: String) -> Bool {
        var whole = 0, mixed = 0
        for word in text.split(whereSeparator: { !$0.isLetter }) {
            let cyrillic = word.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
            guard cyrillic else { continue }
            if word.unicodeScalars.contains(where: { $0.isASCII }) { mixed += 1 } else if word.count >= 2 { whole += 1 }
        }
        return whole > 0 && whole >= 3 * mixed
    }

    // MARK: Cues

    /// The cues of an SRT or WebVTT text, sorted by when they start. It is lenient, as subtitle
    /// files from the web need: a missing blank line between cues, hours left out, a comma or a dot
    /// before the milliseconds, Windows line endings and SRT's coordinates are all read. Blocks
    /// without a timing line (WebVTT's header, NOTE, STYLE and REGION) are skipped, and so are cues
    /// that end before they start or say nothing. SRT's font and ASS-style tags are dropped.
    public static func parse(_ text: String) -> [SubtitleCue] {
        var text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let isWebVTT = text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("WEBVTT")
        var cues: [SubtitleCue] = []
        var current: (start: Double, end: Double, settings: String, lines: [String])?

        func finish() {
            guard let cue = current else { return }
            current = nil
            var lines = cue.lines
            while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
            let body = cleaned(lines.joined(separator: "\n"), fromWebVTT: isWebVTT)
            guard cue.end > cue.start, !body.isEmpty else { return }
            cues.append(SubtitleCue(start: cue.start, end: cue.end, text: body, settings: cue.settings))
        }

        var previousBlank = true
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if let timing = timing(line) {
                // An SRT index right above the timing line belongs to this cue, not the one before.
                if var open = current, let last = open.lines.last, Int(last.trimmingCharacters(in: .whitespaces)) != nil,
                   !previousBlank {
                    open.lines.removeLast()
                    current = open
                }
                finish()
                current = (timing.start, timing.end, isWebVTT ? timing.settings : "", [])
                previousBlank = false
                continue
            }
            let blank = line.trimmingCharacters(in: .whitespaces).isEmpty
            if blank {
                // A blank line ends a cue.
                finish()
            } else if current != nil {
                current?.lines.append(line)
            }
            previousBlank = blank
        }
        finish()
        // A stable sort: WebVTT needs cues in the order they start.
        return cues.enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
    }

    /// The timing line of a cue, "00:01:02,500 --> 00:01:04,000" and its WebVTT settings, or nil.
    static func timing(_ line: String) -> (start: Double, end: Double, settings: String)? {
        let parts = line.components(separatedBy: "-->")
        guard parts.count == 2, let start = seconds(parts[0].trimmingCharacters(in: .whitespaces)) else { return nil }
        let rest = parts[1].trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1).map(String.init)
        guard let first = rest.first, let end = seconds(first) else { return nil }
        // SRT's "X1:… X2:… Y1:… Y2:…" coordinates are no WebVTT settings.
        let settings = rest.count > 1 && !rest[1].uppercased().hasPrefix("X1:") ? rest[1].trimmingCharacters(in: .whitespaces) : ""
        return (start, end, settings)
    }

    /// Seconds from "hh:mm:ss,mmm", "hh:mm:ss.mmm" or "mm:ss.mmm"; nil for anything else.
    static func seconds(_ text: String) -> Double? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard (2...3).contains(parts.count), let last = parts.last else { return nil }
        let fraction = last.split(whereSeparator: { $0 == "," || $0 == "." }).map(String.init)
        guard fraction.count == 2, (1...3).contains(fraction[1].count), fraction[1].allSatisfy(\.isASCIIDigit),
              let secondsPart = Int(fraction[0]), secondsPart < 60, fraction[0].allSatisfy(\.isASCIIDigit),
              let milliseconds = Int(fraction[1].padding(toLength: 3, withPad: "0", startingAt: 0)) else { return nil }
        let leading = parts.dropLast()
        guard leading.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCIIDigit) }) else { return nil }
        let numbers = leading.compactMap { Int($0) }
        let minutes = numbers.last ?? 0
        let hours = numbers.count == 2 ? numbers[0] : 0
        guard minutes < 60 || numbers.count == 1 else { return nil }
        return Double(hours * 3600 + minutes * 60 + secondsPart) + Double(milliseconds) / 1000
    }

    /// Cue text as WebVTT has it. WebVTT text is kept as it is, apart from "-->", which no cue may
    /// hold. SRT text keeps its `<i>`, `<b>` and `<u>` and loses its other tags, such as `<font>`
    /// and ASS-style `{\an8}`, and its `&` and `<` are escaped.
    private static func cleaned(_ text: String, fromWebVTT: Bool) -> String {
        var text = text.replacingOccurrences(of: "-->", with: "→")
        if !fromWebVTT {
            text = text.replacingOccurrences(of: #"\{\\[^}]*\}"#, with: "", options: .regularExpression)
            var kept = ""
            var rest = Substring(text)
            while let open = rest.firstIndex(of: "<") {
                kept += escaped(rest[..<open])
                if let close = rest[open...].firstIndex(of: ">") {
                    let tag = rest[open...close].lowercased()
                    if ["<i>", "</i>", "<b>", "</b>", "<u>", "</u>"].contains(tag) { kept += tag }
                    rest = rest[rest.index(after: close)...]
                } else {
                    kept += "&lt;"
                    rest = rest[rest.index(after: open)...]
                }
            }
            text = kept + escaped(rest)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func escaped(_ text: Substring) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
    }

    /// `cues` as a WebVTT document.
    public static func webVTT(_ cues: [SubtitleCue]) -> String {
        var document = "WEBVTT\n"
        for cue in cues {
            document += "\n" + timestamp(cue.start) + " --> " + timestamp(cue.end)
            if !cue.settings.isEmpty { document += " " + cue.settings }
            document += "\n" + cue.text + "\n"
        }
        return document
    }

    /// "hh:mm:ss.mmm".
    static func timestamp(_ seconds: Double) -> String {
        let total = Int((max(0, seconds) * 1000).rounded())
        let milliseconds = total % 1000, wholeSeconds = total / 1000
        return String(format: "%02d:%02d:%02d.%03d", wholeSeconds / 3600, wholeSeconds / 60 % 60, wholeSeconds % 60, milliseconds)
    }

    // MARK: Language

    /// The language a subtitle file's name states, as players name them: "Film.en.srt",
    /// "Film.eng.srt", "Film.English.srt", "Film.pt-BR.srt" or "Film.ru.forced.srt". Nil when it
    /// states none.
    public static func language(fromFileName name: String) -> String? {
        let stem = (name as NSString).deletingPathExtension
        let candidates = Array(stem.split(separator: ".").map(String.init).dropFirst().reversed())
        // The last part names the language, unless it is a flag such as "forced" or "sdh" after it.
        for (offset, part) in candidates.enumerated() {
            if flags.contains(part.lowercased()), offset < candidates.count - 1 { continue }
            return languageTag(part)
        }
        return nil
    }

    /// Words subtitle file names carry after the language. "hi" (hearing impaired) is also Hindi's
    /// code, which it stands for only on its own.
    private static let flags: Set<String> = ["forced", "sdh", "cc", "hi", "default", "full", "signs", "songs"]

    /// A BCP 47 tag for an ISO 639 code ("en", "eng"), a tag with a region or script ("pt-BR",
    /// "zh-Hans"), or a language's name in English or in itself ("English", "Русский"). A code is
    /// written in lower or upper case, so that a title's last word, such as "It" or "New", isn't
    /// taken for one.
    static func languageTag(_ word: String) -> String? {
        let pieces = word.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        guard let written = pieces.first else { return nil }
        let first = written.lowercased()
        if (2...3).contains(first.count), first.allSatisfy(\.isASCIILetter) {
            guard written == first || written == written.uppercased() else { return nil }
            let code = Locale.LanguageCode(first)
            guard code.isISOLanguage, let short = code.identifier(.alpha2) ?? code.identifier(.alpha3) else { return nil }
            var tag = short
            for piece in pieces.dropFirst() {
                if piece.count == 2, piece.allSatisfy(\.isASCIILetter) { tag += "-" + piece.uppercased() }
                else if piece.count == 4, piece.allSatisfy(\.isASCIILetter) { tag += "-" + piece.prefix(1).uppercased() + piece.dropFirst().lowercased() }
                else { return pieces.count == 1 ? tag : nil }
            }
            return tag
        }
        return pieces.count == 1 ? languageNames[first] : nil
    }

    /// Every ISO language's name in English and in itself, lowercased, with its code.
    private static let languageNames: [String: String] = {
        var names: [String: String] = [:]
        let english = Locale(identifier: "en")
        for code in Locale.LanguageCode.isoLanguageCodes {
            guard let tag = code.identifier(.alpha2) else { continue }
            for name in [english.localizedString(forLanguageCode: tag), Locale(identifier: tag).localizedString(forLanguageCode: tag)] {
                if let name, names[name.lowercased()] == nil { names[name.lowercased()] = tag }
            }
        }
        return names
    }()

    /// The language most of `cues` are in, when it can be told with some confidence.
    public static func language(of cues: [SubtitleCue]) -> String? {
        let sample = cues.prefix(400).map { $0.text.replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression) }
            .joined(separator: "\n")
        guard sample.count >= 20 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first, confidence >= 0.5,
              language != .undetermined else { return nil }
        return language.rawValue
    }

    /// Whether `subtitle` is named for `media`, as "Film.srt" and "Film.en.srt" are for "Film.mp4".
    public static func belongs(_ subtitle: URL, to media: URL) -> Bool {
        let stem = media.deletingPathExtension().lastPathComponent.lowercased()
        let name = subtitle.deletingPathExtension().lastPathComponent.lowercased()
        return name == stem || name.hasPrefix(stem + ".")
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
    var isASCIILetter: Bool { isASCII && isLetter }
}

extension VideoLibrary {
    /// A subtitle file read and written as a subtitle movie under a staging name, not yet listed.
    struct StagedSubtitle: Sendable {
        let subtitle: Subtitle
        let url: URL
    }

    /// Reads `source` with file coordination, so that iCloud Drive and other providers download it
    /// first, and writes its cues as a subtitle movie, `Subtitles/.importing-<id>.mov`. The
    /// subtitle's language is the one its file name states, else the one its text is in.
    nonisolated func stageSubtitles(from source: URL) async throws -> StagedSubtitle {
        guard source.isFileURL, SubtitleFile.isSubtitle(source) else { throw LibraryError.unsupportedSubtitleType }
        let cues = try SubtitleFile.cues(in: try await Self.readSubtitleFile(source))
        let name = source.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle = Subtitle(language: SubtitleFile.language(fromFileName: source.lastPathComponent)
                                    ?? SubtitleFile.language(of: cues),
                                name: name.isEmpty ? "Subtitles" : String(name.prefix(200)))
        let folder = subtitlesDirectory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = folder.appendingPathComponent(Self.importingPrefix + subtitle.id.uuidString.lowercased() + ".vtt")
        let movie = folder.appendingPathComponent(Self.importingPrefix + Self.subtitleFileName(subtitle.id))
        defer { try? FileManager.default.removeItem(at: text) }
        do {
            try Data(SubtitleFile.webVTT(cues).utf8).write(to: text, options: .atomic)
            try await SubtitleMovie.write(from: text, to: movie)
        } catch {
            try? FileManager.default.removeItem(at: movie)
            throw LibraryError.invalidSubtitles
        }
        return StagedSubtitle(subtitle: subtitle, url: movie)
    }

    /// A subtitle file's bytes, read inside coordinated access; files over 10 MB are no subtitles.
    private static func readSubtitleFile(_ url: URL) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            var coordinationError: NSError?
            var result: Result<Data, any Error> = .failure(LibraryError.invalidSubtitles)
            NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError) { readable in
                result = Result {
                    let size = (try? readable.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                    guard size <= SubtitleFile.maximumBytes else { throw LibraryError.invalidSubtitles }
                    return try Data(contentsOf: readable)
                }
            }
            if let coordinationError { throw coordinationError }
            return try result.get()
        }.value
    }
}

/// A subtitle movie: one text track, its samples in the same file. Playback adds its track to the
/// video's own (see `SubtitleMovie.playable`), which the player's subtitle menu then lists.
public enum SubtitleMovie {
    /// Writes the WebVTT file `source` as a subtitle movie at `destination`, in milliseconds.
    static func write(from source: URL, to destination: URL) async throws {
        try? FileManager.default.removeItem(at: destination)
        let asset = AVURLAsset(url: source)
        // AVFoundation's own `load(.tracks)`, not the imported `loadTracks(withMediaType:)`: see Loudness.measureHere.
        guard let track = try await asset.load(.tracks).first(where: { $0.mediaType == .text }) else {
            throw LibraryError.invalidSubtitles
        }
        let range = try await track.load(.timeRange)
        let movie = try AVMutableMovie(settingsFrom: nil, options: nil)
        movie.timescale = 1000
        movie.defaultMediaDataStorage = AVMediaDataStorage(url: destination, options: nil)
        guard let added = movie.addMutableTrack(withMediaType: .text, copySettingsFrom: nil, options: nil) else {
            throw LibraryError.invalidSubtitles
        }
        try added.insertTimeRange(range, of: track, at: range.start, copySampleData: true)
        try movie.writeHeader(to: destination, fileType: .mov, options: .addMovieHeaderToDestination)
    }

    /// Whether `url` is a subtitle movie: a movie with a text track, as `write(from:to:)` makes them.
    static func isSubtitleMovie(_ url: URL) async -> Bool {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size > 0, size <= SubtitleFile.maximumBytes * 4 else { return false }
        // AVFoundation's own `load(.tracks)`, not the imported `loadTracks(withMediaType:)`: see Loudness.measureHere.
        let tracks = (try? await AVURLAsset(url: url).load(.tracks)) ?? []
        return tracks.contains { $0.mediaType == .text }
    }

    /// A subtitle to lay over a video: its movie, its language and the name its file had.
    public struct Track: Sendable, Equatable {
        public let id: UUID
        public let url: URL
        public let language: String?
        public let name: String

        public init(id: UUID, url: URL, language: String?, name: String) {
            self.id = id
            self.url = url
            self.language = language
            self.name = name
        }
    }

    /// The metadata key that marks a track laid over a video with its subtitle's id, so that the
    /// option the subtitle menu shows for it can be told apart.
    public static let identifierKey = "com.jobloom.trice.subtitle"

    /// The video at `media`, `duration` seconds long, with `subtitles` laid over it: each a text
    /// track in the group of subtitles the player's menu offers, in the video's own group of
    /// subtitles if it has one. A subtitle gets its language, and its file's name too where the
    /// language is unknown or another subtitle has it, so that the menu tells them apart. The
    /// subtitles' samples stay in their files; nothing is written. Nil when the video can't be read
    /// this way or none of the subtitles can; the video then plays without them.
    public static func playable(_ media: URL, duration: Double, subtitles: [Track]) -> AVMutableMovie? {
        guard !subtitles.isEmpty, duration > 0 else { return nil }
        let movie = AVMutableMovie(url: media, options: nil)
        guard !movie.tracks.isEmpty else { return nil }
        let legible: Set<AVMediaType> = [.text, .subtitle, .closedCaption]
        let ownLegible = movie.tracks.filter { legible.contains($0.mediaType) }
        let group = ownLegible.map(\.alternateGroupID).first { $0 != 0 } ?? ((movie.tracks.map(\.alternateGroupID).max() ?? 0) + 1)
        var languages = ownLegible.map { $0.extendedLanguageTag ?? $0.languageCode ?? "und" }
        languages += subtitles.map { $0.language ?? "und" }
        let end = CMTime(seconds: duration, preferredTimescale: 1000)
        // The subtitle movies live as long as the movie their tracks went into: a track whose movie
        // is gone has no samples to give.
        var sources: [AVMutableMovie] = []
        for subtitle in subtitles {
            let source = AVMutableMovie(url: subtitle.url, options: nil)
            guard let text = source.tracks(withMediaType: .text).first else { continue }
            let range = text.mediaPresentationTimeRange
            let length = CMTimeMinimum(range.duration, CMTimeSubtract(end, range.start))
            guard length > .zero, let track = movie.addMutableTrack(withMediaType: .text, copySettingsFrom: nil, options: nil)
            else { continue }
            do {
                try track.insertTimeRange(CMTimeRange(start: range.start, duration: length), of: text, at: range.start,
                                          copySampleData: false)
            } catch {
                movie.removeTrack(track)
                continue
            }
            sources.append(source)
            let tag = subtitle.language ?? "und"
            track.extendedLanguageTag = tag
            track.languageCode = Locale.Language(identifier: tag).languageCode?.identifier(.alpha3) ?? "und"
            track.alternateGroupID = group
            track.isEnabled = false
            var metadata = [marker(subtitle.id)]
            if subtitle.language == nil || languages.filter({ $0 == tag }).count > 1 {
                metadata.append(title(subtitle.name))
            }
            track.metadata = metadata
        }
        guard !sources.isEmpty else { return nil }
        objc_setAssociatedObject(movie, &sourcesKey, sources, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return movie
    }

    nonisolated(unsafe) private static var sourcesKey: UInt8 = 0

    /// The subtitle id a track laid over a video carries, read from the metadata the player's
    /// subtitle menu gives its option.
    public static func subtitleID(in metadata: [AVMetadataItem]) async -> UUID? {
        guard let marker = metadata.first(where: { ($0.key as? String) == identifierKey }),
              let text = try? await marker.load(.stringValue) else { return nil }
        return UUID(uuidString: text)
    }

    private static func marker(_ id: UUID) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.keySpace = .quickTimeMetadata
        item.key = identifierKey as NSString
        item.value = id.uuidString as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }

    /// A track's name, which the subtitle menu shows next to its language.
    private static func title(_ name: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = .quickTimeMetadataTitle
        item.value = name as NSString
        return item
    }
}
