import Foundation

/// A song's title and artist, cleaned from how YouTube names music videos: "Artist - Song (Official
/// Video) [4K]" becomes "Song" by "Artist". Trice suggests it and the person confirms it, in the
/// download sheet for music and with Clean Up in Get Info; nothing is renamed without them.
///
/// The rules:
/// - Brackets that only say what kind of upload it is go: "(Official Video)", "[4K]", "(Lyrics)",
///   "【MV】", "(Video Oficial)", "(Official Audio 2019)". Brackets with anything else stay: "(feat.
///   Other)", "(Live at Wembley)", "(Remix)", "(Taylor's Version)".
/// - So do trailing parts after " | ", " // " or a dash that say only that: "| Official Video".
/// - "Artist - Song" (a dash with spaces around it, so "Jay-Z" stays whole) splits into the artist
///   and the song, and `Artist "Song"` too. When the channel is the part after the dash, the two
///   are swapped: "Song - Artist" on Artist's channel.
/// - Without an artist in the title, the channel is the artist, without YouTube's " - Topic" or
///   "VEVO": "Adele - Topic" and "AdeleVEVO" are Adele.
public struct MusicTitle: Equatable, Sendable {
    public let title: String
    public let artist: String?

    public init(title: String, artist: String?) {
        self.title = title
        self.artist = artist
    }

    /// Cleans `title`, a YouTube video's; `channel` is the channel it came from, or the item's artist.
    public init(cleaning title: String, channel: String?) {
        let original = Self.collapsed(title)
        let channelArtist = Self.artist(fromChannel: channel)
        var text = Self.removingNoiseGroups(original)
        text = Self.removingNoiseSegments(text, separators: [" | ", " // "])
        var parts = Self.split(text, separators: [" - ", " – ", " — ", " ~ "])
        while parts.count > 1, let last = parts.last, Self.isNoise(last) { parts.removeLast() }

        var artist: String?
        var song: String
        if parts.count > 1 {
            artist = parts[0]
            song = parts.dropFirst().joined(separator: " - ")
            if let channelArtist, Self.sameName(song, channelArtist), !Self.sameName(parts[0], channelArtist) {
                (artist, song) = (channelArtist, parts[0])
            }
        } else if let (left, quoted) = Self.quotedTitle(parts.first ?? text) {
            artist = left
            song = quoted
        } else {
            song = parts.first ?? text
        }
        song = Self.unquoted(Self.trimmed(song))
        if let named = artist.map(Self.trimmed), !named.isEmpty { artist = named } else { artist = channelArtist }
        self.init(title: song.isEmpty ? original : song, artist: artist)
    }

    /// Whether this differs from an item's title and artist as they are: a suggestion worth showing.
    public func differs(fromTitle title: String, artist: String?) -> Bool {
        self.title != Self.collapsed(title) || (self.artist ?? "") != Self.collapsed(artist ?? "")
    }

    // MARK: Rules

    /// Words that, alone, say a bracket or a trailing part only describes the upload.
    static let noiseWords: Set<String> = [
        "official", "officiel", "officielle", "oficial", "ufficiale", "offiziell", "offizielle", "offizielles",
        "video", "vídeo", "videoclip", "clip", "audio", "lyric", "lyrics", "letra", "visualizer", "visualiser",
        "mv", "m/v", "hd", "hq", "4k", "8k", "uhd", "1080p", "720p", "1440p", "2160p", "4320p", "60fps",
    ]
    /// Words such a bracket may also have, which say nothing of the song on their own.
    static let fillerWords: Set<String> = [
        "music", "musical", "musica", "música", "musique", "the", "with", "full", "song", "track", "new", "out",
        "now", "premiere", "original", "and", "&",
    ]

    /// "Official Video", "4K", "Lyrics", "Official Audio 2019": noise words and fillers, at least one
    /// noise word, and nothing else.
    static func isNoise(_ text: String) -> Bool {
        let words = text.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "/" || $0 == "'" || $0 == "&") }
        var hasNoise = false
        for word in words.map(String.init) {
            if noiseWords.contains(word) {
                hasNoise = true
            } else if !fillerWords.contains(word), !isYear(word) {
                return false
            }
        }
        return hasNoise
    }

    private static func isYear(_ word: String) -> Bool {
        word.count == 4 && (word.hasPrefix("19") || word.hasPrefix("20")) && word.allSatisfy(\.isNumber)
    }

    private static let brackets: [(Character, Character)] = [("(", ")"), ("[", "]"), ("【", "】"), ("{", "}"), ("「", "」")]

    /// Takes out every bracketed group that is noise, with its brackets.
    static func removingNoiseGroups(_ text: String) -> String {
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if let pair = brackets.first(where: { $0.0 == character }),
               let close = text[text.index(after: index)...].firstIndex(of: pair.1) {
                let inside = String(text[text.index(after: index)..<close])
                let group = text[index...close]
                if !inside.contains(pair.0), isNoise(inside) || inside.allSatisfy(\.isWhitespace) {
                    index = text.index(after: close)
                    continue
                }
                result += group
                index = text.index(after: close)
                continue
            }
            result.append(character)
            index = text.index(after: index)
        }
        return collapsed(result)
    }

    /// Drops the parts after `separators` that are noise, such as "| Official Video".
    private static func removingNoiseSegments(_ text: String, separators: [String]) -> String {
        var parts = split(text, separators: separators)
        while parts.count > 1, let last = parts.last, isNoise(last) { parts.removeLast() }
        return parts.joined(separator: " | ")
    }

    /// `text` cut at each of `separators`, the parts trimmed and the empty ones left out.
    private static func split(_ text: String, separators: [String]) -> [String] {
        var parts = [text]
        for separator in separators {
            parts = parts.flatMap { $0.components(separatedBy: separator) }
        }
        return parts.map(trimmed).filter { !$0.isEmpty }
    }

    /// `Artist "Song"`: the artist and the song in quotes.
    private static func quotedTitle(_ text: String) -> (String, String)? {
        let quotes: [(Character, Character)] = [("\"", "\""), ("“", "”"), ("«", "»")]
        guard let last = text.last, let pair = quotes.first(where: { $0.1 == last }),
              let open = text.dropLast().firstIndex(of: pair.0) else { return nil }
        let artist = trimmed(String(text[..<open]))
        let song = trimmed(String(text[text.index(after: open)..<text.index(before: text.endIndex)]))
        guard !artist.isEmpty, !song.isEmpty else { return nil }
        return (artist, song)
    }

    /// Without the quotes around the whole of `text`.
    private static func unquoted(_ text: String) -> String {
        let quotes: [(Character, Character)] = [("\"", "\""), ("“", "”"), ("«", "»")]
        guard text.count > 2, let first = text.first, let last = text.last,
              quotes.contains(where: { $0.0 == first && $0.1 == last }) else { return text }
        return trimmed(String(text.dropFirst().dropLast()))
    }

    /// The artist a channel stands for: "Adele - Topic" and "AdeleVEVO" are Adele, and
    /// "TaylorSwiftVEVO" is Taylor Swift.
    static func artist(fromChannel channel: String?) -> String? {
        guard var name = channel.map(collapsed), !name.isEmpty else { return nil }
        if name.hasSuffix(" - Topic") { name = String(name.dropLast(8)) }
        if name.count > 4, name.lowercased().hasSuffix("vevo"), name.dropLast(4).last?.isWhitespace == false {
            name = spacedWords(String(name.dropLast(4)))
        }
        name = trimmed(name)
        return name.isEmpty ? nil : name
    }

    /// "TaylorSwift" as "Taylor Swift": a space where a lowercase letter meets a capital.
    private static func spacedWords(_ text: String) -> String {
        var result = ""
        var previous: Character?
        for character in text {
            if let previous, previous.isLowercase, character.isUppercase { result.append(" ") }
            result.append(character)
            previous = character
        }
        return result
    }

    static func sameName(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
    }

    /// One space between words, none at the ends.
    static func collapsed(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Without spaces, dashes or bars left at the ends.
    private static func trimmed(_ text: String) -> String {
        collapsed(text).trimmingCharacters(in: CharacterSet(charactersIn: " -–—|~/:·"))
    }
}
