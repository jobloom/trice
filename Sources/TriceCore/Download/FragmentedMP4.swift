import Foundation

/// YouTube's separate picture and sound streams are fragmented MP4 files: every sample is in a
/// movie fragment (`moof` + `mdat`), and the `moov` holds an `mvex` and empty sample tables. Their
/// `moov` still states the whole video's length in its `mvhd`, and in each track's `tkhd` and
/// `mdhd`. AVFoundation adds that stated length to the fragments' own, so a 150-second stream reads
/// as 300 seconds and the combined video comes out twice as long. A fragmented file should state no
/// duration there, so before such a stream is combined those fields are set to zero, in place.
///
/// The fields have a fixed width (32 bits in version 0 boxes, 64 in version 1), so nothing is
/// resized. The whole structure is read and checked before anything is written: a file that does
/// not read cleanly is left exactly as it is, and so is a file that is not fragmented.
enum FragmentedMP4 {
    enum Outcome: Equatable, Sendable {
        /// No `mvex` in the `moov`: an ordinary movie, left as it is.
        case notFragmented
        /// The number of duration fields set to zero.
        case cleared(fields: Int)
        /// Why the structure could not be read. Nothing was written.
        case unreadable(String)
    }

    /// A duration field in the `moov`, at an absolute offset in the file.
    struct DurationField: Equatable, Sendable {
        let box: String
        let offset: UInt64
        /// 4 or 8 bytes.
        let width: Int
        /// The timescale the duration counts in: the movie's for `mvhd` and `tkhd`, the track's
        /// media timescale for `mdhd`.
        let timescale: UInt32
    }

    struct Structure: Equatable, Sendable {
        let isFragmented: Bool
        let fields: [DurationField]
    }

    struct Malformed: Error, Equatable {
        let reason: String
    }

    static func clearDeclaredDurations(in url: URL) -> Outcome {
        let structure: Structure
        do { structure = try read(url) } catch let error as Malformed {
            return .unreadable(error.reason)
        } catch {
            return .unreadable(error.localizedDescription)
        }
        guard structure.isFragmented else { return .notFragmented }
        do {
            let handle = try FileHandle(forUpdating: url)
            defer { try? handle.close() }
            for field in structure.fields {
                try handle.seek(toOffset: field.offset)
                try handle.write(contentsOf: Data(count: field.width))
            }
            try handle.synchronize()
        } catch {
            return .unreadable("The durations could not be written: \(error.localizedDescription)")
        }
        return .cleared(fields: structure.fields.count)
    }

    /// Reads the top-level boxes and the `moov`'s `mvhd`, `mvex` and each track's `tkhd` and
    /// `mdhd`, checking every size against its parent.
    static func read(_ url: URL) throws -> Structure {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        var offset: UInt64 = 0
        var moovRange: (start: UInt64, size: UInt64)?
        while offset < fileSize {
            try handle.seek(toOffset: offset)
            let header = try handle.read(upToCount: 16) ?? Data()
            guard header.count >= 8 else { throw Malformed(reason: "A box header at \(offset) is cut off.") }
            let type = fourCC(header, at: 4)
            var size = UInt64(uint32(header, at: 0))
            var headerSize: UInt64 = 8
            if size == 1 {
                guard header.count >= 16 else { throw Malformed(reason: "The size of '\(type)' at \(offset) is cut off.") }
                size = uint64(header, at: 8)
                headerSize = 16
            } else if size == 0 {
                size = fileSize - offset
            }
            guard size >= headerSize, size <= fileSize - offset else {
                throw Malformed(reason: "'\(type)' at \(offset) claims \(size) bytes, past the end of the file.")
            }
            if type == "moov" {
                guard moovRange == nil else { throw Malformed(reason: "The file has more than one 'moov'.") }
                moovRange = (offset, size)
            }
            offset += size
        }
        guard let moov = moovRange else { throw Malformed(reason: "The file has no 'moov'.") }
        guard moov.size <= 64 * 1024 * 1024 else { throw Malformed(reason: "The 'moov' is unexpectedly large.") }
        try handle.seek(toOffset: moov.start)
        guard let bytes = try handle.read(upToCount: Int(moov.size)), UInt64(bytes.count) == moov.size else {
            throw Malformed(reason: "The 'moov' could not be read.")
        }
        return try parseMovie(bytes, at: moov.start)
    }

    private struct Box {
        let type: String
        /// Offsets within the parsed bytes.
        let start: Int
        let bodyStart: Int
        let end: Int
        var bodyCount: Int { end - bodyStart }
    }

    /// `moov` holds one `mvhd`, its tracks and, when it is fragmented, an `mvex`.
    private static func parseMovie(_ bytes: Data, at fileOffset: UInt64) throws -> Structure {
        let data = [UInt8](bytes)
        guard let moov = try children(of: data, from: 0, to: data.count).first, moov.type == "moov",
              moov.end == data.count else { throw Malformed(reason: "The 'moov' box is malformed.") }
        let contents = try children(of: data, from: moov.bodyStart, to: moov.end)
        let headers = contents.filter { $0.type == "mvhd" }
        guard headers.count == 1, let mvhd = headers.first else {
            throw Malformed(reason: "The 'moov' has \(headers.count) 'mvhd' boxes instead of one.")
        }
        let movieTimescale = try timescale(of: mvhd, in: data)
        var fields = [try durationField(of: mvhd, in: data, fileOffset: fileOffset, timescale: movieTimescale)]
        for trak in contents where trak.type == "trak" {
            let parts = try children(of: data, from: trak.bodyStart, to: trak.end)
            let tkhds = parts.filter { $0.type == "tkhd" }
            let mdias = parts.filter { $0.type == "mdia" }
            guard tkhds.count == 1, mdias.count == 1, let tkhd = tkhds.first, let mdia = mdias.first else {
                throw Malformed(reason: "A track does not have one 'tkhd' and one 'mdia'.")
            }
            fields.append(try durationField(of: tkhd, in: data, fileOffset: fileOffset, timescale: movieTimescale))
            let mdhds = try children(of: data, from: mdia.bodyStart, to: mdia.end).filter { $0.type == "mdhd" }
            guard mdhds.count == 1, let mdhd = mdhds.first else {
                throw Malformed(reason: "A track's 'mdia' does not have one 'mdhd'.")
            }
            fields.append(try durationField(of: mdhd, in: data, fileOffset: fileOffset,
                                            timescale: try timescale(of: mdhd, in: data)))
        }
        guard fields.count > 1 else { throw Malformed(reason: "The 'moov' has no tracks.") }
        return Structure(isFragmented: contents.contains { $0.type == "mvex" }, fields: fields)
    }

    /// The boxes in `data[from..<to]`, each checked to fit inside it.
    private static func children(of data: [UInt8], from start: Int, to end: Int) throws -> [Box] {
        var boxes: [Box] = []
        var offset = start
        while offset < end {
            guard end - offset >= 8 else { throw Malformed(reason: "A box header inside the 'moov' is cut off.") }
            let type = fourCC(data, at: offset + 4)
            var size = UInt64(uint32(data, at: offset))
            var headerSize = 8
            if size == 1 {
                guard end - offset >= 16 else { throw Malformed(reason: "The size of '\(type)' is cut off.") }
                size = uint64(data, at: offset + 8)
                headerSize = 16
            } else if size == 0 {
                size = UInt64(end - offset)
            }
            guard size >= UInt64(headerSize), size <= UInt64(end - offset) else {
                throw Malformed(reason: "'\(type)' inside the 'moov' claims more bytes than its parent has.")
            }
            boxes.append(Box(type: type, start: offset, bodyStart: offset + headerSize, end: offset + Int(size)))
            offset += Int(size)
        }
        return boxes
    }

    /// The duration of an `mvhd`, `tkhd` or `mdhd` full box: after version and flags come creation
    /// and modification times (32 or 64 bits each), then the timescale (`mvhd`, `mdhd`) or the
    /// track ID and a reserved word (`tkhd`), then the duration.
    private static func durationField(of box: Box, in data: [UInt8], fileOffset: UInt64,
                                      timescale: UInt32) throws -> DurationField {
        guard box.bodyCount >= 4 else { throw Malformed(reason: "'\(box.type)' is too short for its version.") }
        let version = data[box.bodyStart]
        guard version <= 1 else { throw Malformed(reason: "'\(box.type)' has unknown version \(version).") }
        let width = version == 1 ? 8 : 4
        let offset = box.type == "tkhd" ? (version == 1 ? 28 : 20) : (version == 1 ? 24 : 16)
        guard box.bodyCount >= offset + width else {
            throw Malformed(reason: "'\(box.type)' is too short to hold its duration.")
        }
        return DurationField(box: box.type, offset: fileOffset + UInt64(box.bodyStart + offset), width: width,
                             timescale: timescale)
    }

    /// The timescale of an `mvhd` or `mdhd`, after version, flags and the two times.
    private static func timescale(of box: Box, in data: [UInt8]) throws -> UInt32 {
        guard box.bodyCount >= 4, data[box.bodyStart] <= 1 else {
            throw Malformed(reason: "'\(box.type)' is too short or of an unknown version.")
        }
        let offset = data[box.bodyStart] == 1 ? 20 : 12
        guard box.bodyCount >= offset + 4 else { throw Malformed(reason: "'\(box.type)' is too short.") }
        return uint32(data, at: box.bodyStart + offset)
    }

    private static func uint32<Bytes: RandomAccessCollection<UInt8>>(_ bytes: Bytes, at offset: Int) -> UInt32
    where Bytes.Index == Int {
        (0..<4).reduce(UInt32(0)) { $0 << 8 | UInt32(bytes[bytes.startIndex + offset + $1]) }
    }

    private static func uint64<Bytes: RandomAccessCollection<UInt8>>(_ bytes: Bytes, at offset: Int) -> UInt64
    where Bytes.Index == Int {
        (0..<8).reduce(UInt64(0)) { $0 << 8 | UInt64(bytes[bytes.startIndex + offset + $1]) }
    }

    private static func fourCC<Bytes: RandomAccessCollection<UInt8>>(_ bytes: Bytes, at offset: Int) -> String
    where Bytes.Index == Int {
        let scalars = (0..<4).map { bytes[bytes.startIndex + offset + $0] }
        return String(decoding: scalars.map { (0x20...0x7E).contains($0) ? $0 : 0x3F }, as: UTF8.self)
    }
}
