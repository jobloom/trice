import Foundation
import Testing
@testable import TriceCore

/// Builds MP4 boxes byte by byte, in the layouts ISO/IEC 14496-12 gives `mvhd`, `tkhd` and `mdhd`.
private enum Boxes {
    static func u32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
    static func u64(_ value: UInt64) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }

    static func box(_ type: String, _ payload: Data) -> Data {
        u32(UInt32(8 + payload.count)) + Data(type.utf8) + payload
    }

    /// A box whose size is given in the 64-bit field after `size == 1`.
    static func largeBox(_ type: String, _ payload: Data) -> Data {
        u32(1) + Data(type.utf8) + u64(UInt64(16 + payload.count)) + payload
    }

    static func mvhd(version: UInt8, timescale: UInt32, duration: UInt64) -> Data {
        let times = version == 1 ? u64(3_700_000_000) + u64(3_700_000_001) : u32(3_700_000_000) + u32(3_700_000_001)
        let length = version == 1 ? u64(duration) : u32(UInt32(duration))
        // Rate, volume, reserved, matrix, pre-defined and next track ID.
        return box("mvhd", Data([version, 0, 0, 0]) + times + u32(timescale) + length + Data(repeating: 0x11, count: 80))
    }

    static func tkhd(version: UInt8, trackID: UInt32, duration: UInt64) -> Data {
        let times = version == 1 ? u64(3_700_000_000) + u64(3_700_000_001) : u32(3_700_000_000) + u32(3_700_000_001)
        let length = version == 1 ? u64(duration) : u32(UInt32(duration))
        // Reserved, layer, alternate group, volume, matrix, width and height.
        return box("tkhd", Data([version, 0, 0, 7]) + times + u32(trackID) + u32(0) + length
            + Data(repeating: 0x22, count: 60))
    }

    static func mdhd(version: UInt8, timescale: UInt32, duration: UInt64) -> Data {
        let times = version == 1 ? u64(3_700_000_000) + u64(3_700_000_001) : u32(3_700_000_000) + u32(3_700_000_001)
        let length = version == 1 ? u64(duration) : u32(UInt32(duration))
        return box("mdhd", Data([version, 0, 0, 0]) + times + u32(timescale) + length + Data([0x55, 0xC4, 0, 0]))
    }

    static func track(version: UInt8, id: UInt32, mediaTimescale: UInt32, seconds: UInt64) -> Data {
        box("trak", tkhd(version: version, trackID: id, duration: seconds * 1000)
            + box("mdia", mdhd(version: version, timescale: mediaTimescale, duration: seconds * UInt64(mediaTimescale))
                + box("hdlr", Data(count: 25))))
    }

    /// `ftyp`, a `moov` stating `seconds` and, when fragmented, an `mvex` and one fragment.
    static func movie(version: UInt8 = 0, fragmented: Bool = true, tracks: Int = 1, seconds: UInt64 = 150) -> Data {
        let traks = (1...tracks).map { track(version: version, id: UInt32($0), mediaTimescale: 12_288, seconds: seconds) }
            .reduce(Data(), +)
        let mvex = fragmented ? box("mvex", box("trex", Data(count: 24))) : Data()
        let moov = box("moov", mvhd(version: version, timescale: 1000, duration: seconds * 1000) + traks + mvex)
        let tail = fragmented ? box("moof", box("mfhd", Data(count: 8))) + box("mdat", Data(repeating: 0xAB, count: 64))
            : box("mdat", Data(repeating: 0xAB, count: 64))
        return box("ftyp", Data("dash".utf8) + u32(0) + Data("iso6".utf8)) + moov + tail
    }
}

@Suite final class FragmentedMP4Tests {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func file(_ data: Data) throws -> URL {
        let url = folder.appendingPathComponent(UUID().uuidString + ".mp4")
        try data.write(to: url)
        return url
    }

    /// Every byte outside the duration fields is unchanged, and every duration field is zero.
    private func expectOnlyDurationsCleared(_ url: URL, original: Data, fields: Int) throws {
        let structure = try FragmentedMP4.read(url)
        #expect(structure.fields.count == fields)
        let patched = try Data(contentsOf: url)
        #expect(patched.count == original.count)
        var expected = original
        for field in structure.fields {
            let range = Int(field.offset)..<(Int(field.offset) + field.width)
            #expect(patched[range].allSatisfy { $0 == 0 }, "\(field.box) is zero")
            #expect(original[range].contains { $0 != 0 }, "\(field.box) stated a length before")
            expected.replaceSubrange(range, with: Data(count: field.width))
        }
        #expect(patched == expected)
    }

    @Test(arguments: [UInt8(0), 1])
    func aFragmentedMovieLosesOnlyItsStatedDurations(version: UInt8) throws {
        let original = Boxes.movie(version: version)
        let url = try file(original)
        let before = try FragmentedMP4.read(url)
        #expect(before.isFragmented)
        #expect(before.fields.map(\.box) == ["mvhd", "tkhd", "mdhd"])
        #expect(before.fields.map(\.width) == Array(repeating: version == 1 ? 8 : 4, count: 3))
        #expect(before.fields.map(\.timescale) == [1000, 1000, 12_288])
        #expect(FragmentedMP4.clearDeclaredDurations(in: url) == .cleared(fields: 3))
        try expectOnlyDurationsCleared(url, original: original, fields: 3)
    }

    @Test func everyTrackIsCleared() throws {
        let original = Boxes.movie(tracks: 2)
        let url = try file(original)
        #expect(FragmentedMP4.clearDeclaredDurations(in: url) == .cleared(fields: 5))
        try expectOnlyDurationsCleared(url, original: original, fields: 5)
    }

    @Test func boxesWithA64BitSizeOrRunningToTheEndAreRead() throws {
        let movie = Boxes.movie()
        // The same movie with its mdat given a 64-bit size, then a last box that runs to the end.
        let mdatStart = movie.count - (8 + 64)
        let original = movie.prefix(mdatStart) + Boxes.largeBox("mdat", Data(repeating: 0xAB, count: 64))
            + Boxes.u32(0) + Data("free".utf8) + Data(count: 12)
        let url = try file(Data(original))
        #expect(FragmentedMP4.clearDeclaredDurations(in: url) == .cleared(fields: 3))
        try expectOnlyDurationsCleared(url, original: Data(original), fields: 3)
    }

    @Test func anOrdinaryMovieIsLeftAlone() throws {
        let original = Boxes.movie(fragmented: false)
        let url = try file(original)
        #expect(FragmentedMP4.clearDeclaredDurations(in: url) == .notFragmented)
        #expect(try Data(contentsOf: url) == original)
    }

    @Test func aFileThatDoesNotReadCleanlyIsLeftAsItIs() throws {
        let movie = Boxes.movie()
        var tooShort = movie
        // The mdhd's declared size now ends before its duration field.
        let mdhd = try #require(movie.range(of: Data("mdhd".utf8))).lowerBound - 4
        tooShort.replaceSubrange(mdhd..<(mdhd + 4), with: Boxes.u32(24))
        var wrongVersion = movie
        wrongVersion[try #require(movie.range(of: Data("tkhd".utf8))).upperBound] = 7
        var oversized = movie
        let trak = try #require(movie.range(of: Data("trak".utf8))).lowerBound - 4
        oversized.replaceSubrange(trak..<(trak + 4), with: Boxes.u32(100_000))
        let cases: [(String, Data)] = [
            ("cut off inside the moov", movie.prefix(120)),
            ("cut off inside a box header", movie.prefix(movie.count - 3)),
            ("an mdhd too short for its duration", tooShort),
            ("a tkhd of an unknown version", wrongVersion),
            ("a trak bigger than its moov", oversized),
            ("no moov", Boxes.box("ftyp", Data("dash".utf8)) + Boxes.box("mdat", Data(count: 32))),
            ("not an MP4 at all", Data("not a movie".utf8)),
        ]
        for (name, original) in cases {
            let url = try file(Data(original))
            guard case .unreadable = FragmentedMP4.clearDeclaredDurations(in: url) else {
                Issue.record("\(name) was not reported as unreadable")
                continue
            }
            #expect(try Data(contentsOf: url) == Data(original), "\(name) is left as it was")
        }
    }

    @Test func clearingTwiceChangesNothingMore() throws {
        let url = try file(Boxes.movie(version: 1))
        #expect(FragmentedMP4.clearDeclaredDurations(in: url) == .cleared(fields: 3))
        let once = try Data(contentsOf: url)
        #expect(FragmentedMP4.clearDeclaredDurations(in: url) == .cleared(fields: 3))
        #expect(try Data(contentsOf: url) == once)
    }
}
