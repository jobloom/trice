#if DEBUG
import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import TriceCore

/// The videos in the README screenshots: flat-color landscapes with a title, generated on the
/// device. UI tests ask for them with `TRICE_UI_TEST_SAMPLES=1` next to `TRICE_UI_TEST_LIBRARY=1`,
/// so they only ever go into an empty library of the tests' own. Only Debug builds have them.
extension LibraryModel {
    static let sampleVideosKey = "TRICE_UI_TEST_SAMPLES"
    static let standInImportsKey = "TRICE_UI_TEST_IMPORTS"

    static var wantsSampleVideos: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment[uiTestLibraryKey] == "1" && environment[sampleVideosKey] == "1"
    }

    /// UI tests can't pick a file in the Files picker or the Open panel. With
    /// `TRICE_UI_TEST_IMPORTS=1` next to `TRICE_UI_TEST_LIBRARY=1`, an import takes a generated
    /// two-second movie, "Test clip", instead, into the folder the import was for.
    static var usesStandInImports: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment[uiTestLibraryKey] == "1" && environment[standInImportsKey] == "1"
    }

    static let shareLinkKey = "TRICE_UI_TEST_SHARE_LINK"

    /// UI tests can't use Safari's or YouTube's Share button, so they share from Trice's own share
    /// sheet, which lists Trice's share extension too (#9, P2-13): `TRICE_UI_TEST_SHARE_LINK=<link>`
    /// next to `TRICE_UI_TEST_LIBRARY=1` puts a button below the iPhone and iPad list that shares it.
    static var uiTestShareLink: URL? {
        let environment = ProcessInfo.processInfo.environment
        guard environment[uiTestLibraryKey] == "1", let link = environment[shareLinkKey] else { return nil }
        return URL(string: link)
    }

    /// Imports "Test clip", then "Test clip 2" and so on.
    func importStandInClip(into folderID: UUID?, replacing target: Video? = nil) {
        Self.standInClips += 1
        let name = Self.standInClips == 1 ? "Test clip" : "Test clip \(Self.standInClips)"
        Task {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("StandInImport-" + UUID().uuidString, isDirectory: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let file = folder.appendingPathComponent(name + ".mp4")
                try await makeTestMovie(at: file)
                await importFiles([file], into: folderID, replacing: target)
            } catch {
                problem = "The stand-in clip could not be made. \(error.localizedDescription)"
            }
        }
    }

    private static var standInClips = 0

    /// UI tests can't choose a file in the Open panel or the Files picker: with stand-in imports,
    /// Add Subtitles… adds generated English subtitles, "Test clip.en.srt", to the video.
    func addStandInSubtitles(to id: UUID) {
        Task {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("StandInSubtitles-" + UUID().uuidString, isDirectory: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let file = folder.appendingPathComponent("Test clip.en.srt")
                try Data(Self.standInSubtitles.utf8).write(to: file)
                await addSubtitles([file], to: id)
            } catch {
                problem = "The stand-in subtitles could not be made. \(error.localizedDescription)"
            }
        }
    }

    /// Two cues, in the first two seconds of a stand-in clip.
    static let standInSubtitles = """
        1
        00:00:00,100 --> 00:00:00,900
        Hello from the subtitles.

        2
        00:00:01,000 --> 00:00:01,900
        <i>A second line.</i>
        """

    /// Imports the sample videos as the Files picker would, then gives two of them a saved
    /// position, so their rows show progress and Continue Watching lists them. Three go into a
    /// Video folder, "Landscapes", and two generated songs into a Music folder.
    func importSampleVideos() async {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SampleVideos-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var files: [URL] = []
            // The newest import is listed first, so the first sample is imported last.
            for sample in SampleVideo.all.reversed() {
                let file = folder.appendingPathComponent(sample.title + ".mp4")
                // A busy simulator now and then writes a first frame with a band of garbage across
                // it, which the video's row shows as its thumbnail. Such a movie is written again.
                for attempt in 1...3 {
                    try? FileManager.default.removeItem(at: file)
                    // One frame every four seconds keeps a several-minute video quick to make.
                    try await makeTestMovie(at: file, width: 1280, height: 720, seconds: sample.seconds,
                                            framesPerSecond: 0.25) { context, time in
                        sample.draw(in: context, at: time)
                    }
                    if attempt == 3 { break }
                    if await sample.hasCleanFirstFrame(file) { break }
                }
                files.append(file)
            }
            await importFiles(files)
            for sample in SampleVideo.all where sample.watched > 0 {
                guard let video = videos.first(where: { $0.title == sample.title }) else { continue }
                await saveProgress(video, seconds: video.duration * sample.watched)
            }
            let landscapes = Set(videos.filter { ["Sunrise Ridge", "Forest Trail", "Golden Dunes"].contains($0.title) }.map(\.id))
            _ = await createFolder(named: "Landscapes", kind: .video, moving: landscapes)
            if case let .success(music) = await createFolder(named: "Music", kind: .music) {
                var songs: [URL] = []
                for (title, pitch) in [("Morning Song", 440.0), ("Evening Song", 330.0)] {
                    let file = folder.appendingPathComponent(title + ".m4a")
                    try await writeSampleSong(to: file, pitch: pitch, seconds: 20)
                    songs.append(file)
                }
                await importFiles(songs, into: music.id)
            }
        } catch {
            problem = "The sample videos could not be made. \(error.localizedDescription)"
        }
    }
}

/// A quiet tone of `pitch` hertz, `seconds` long, encoded to AAC: a song for the Music folder.
private func writeSampleSong(to url: URL, pitch: Double, seconds: Double) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
    let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000,
    ])
    input.expectsMediaDataInRealTime = false
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    writer.startSession(atSourceTime: .zero)
    var description = AudioStreamBasicDescription(
        mSampleRate: 44_100, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
        mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
    var format: CMAudioFormatDescription?
    guard CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                         magicCookie: nil, extensions: nil, formatDescriptionOut: &format) == noErr,
          let format else { throw CocoaError(.fileWriteUnknown) }
    let frames = 4_410
    for chunk in 0..<Int(seconds * 10) {
        let deadline = Date().addingTimeInterval(60)
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing, Date() < deadline else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            try await Task.sleep(for: .milliseconds(5))
        }
        var samples = [Int16](repeating: 0, count: frames * 2)
        for index in 0..<frames {
            let value = Int16(sin(Double(chunk * frames + index) * 2 * .pi * pitch / 44_100) * 3_000)
            samples[2 * index] = value
            samples[2 * index + 1] = value
        }
        let length = samples.count * MemoryLayout<Int16>.size
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: length,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block else { throw CocoaError(.fileWriteUnknown) }
        let copied = samples.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
        }
        var sample: CMSampleBuffer?
        guard copied == noErr,
              CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: frames,
                presentationTimeStamp: CMTime(value: Int64(chunk * frames), timescale: 44_100), packetDescriptions: nil,
                sampleBufferOut: &sample) == noErr, let sample, input.append(sample) else {
            throw writer.error ?? CocoaError(.fileWriteUnknown)
        }
    }
    input.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
}

/// One sample video: a sky in bands of color, a sun or moon, and hills listed from back to front.
private struct SampleVideo: Sendable {
    struct Hill: Sendable {
        var color: UInt32
        /// Fractions of the frame's height: the lowest point and how much higher the tops reach.
        var base: Double
        var height: Double
        /// Tops across the frame, and where they start, in fractions of one top.
        var tops: Double
        var phase: Double
        /// Pointed tops, like mountains or trees, rather than rolling ones.
        var pointed = false
    }

    var title: String
    var seconds: Double
    /// How much of it was watched, from 0 to 1.
    var watched = 0.0
    /// Top to bottom.
    var sky: [UInt32]
    var sun: UInt32
    /// The centre, in fractions of the frame from its bottom left, and the radius, in fractions of
    /// its height.
    var sunX: Double
    var sunY: Double
    var sunRadius: Double
    var stars = false
    var hills: [Hill]

    static let all: [SampleVideo] = [
        SampleVideo(title: "Sunrise Ridge", seconds: 204,
                    sky: [0x3B2A6B, 0x63408F, 0x9D4F93, 0xD06D85, 0xF29C7E], sun: 0xFFE3A6,
                    sunX: 0.68, sunY: 0.42, sunRadius: 0.11,
                    hills: [Hill(color: 0x8C5D9F, base: 0.27, height: 0.2, tops: 2.4, phase: 0.35, pointed: true),
                            Hill(color: 0x5D3B7E, base: 0.15, height: 0.17, tops: 3.2, phase: 0.8, pointed: true),
                            Hill(color: 0x33224F, base: 0.0, height: 0.13, tops: 1.3, phase: 0.1)]),
        SampleVideo(title: "Midnight Hills", seconds: 312, watched: 0.62,
                    sky: [0x0A0F2E, 0x121B46, 0x1C2A61, 0x2B3F80], sun: 0xF3EFDA,
                    sunX: 0.8, sunY: 0.6, sunRadius: 0.075, stars: true,
                    hills: [Hill(color: 0x1D2852, base: 0.2, height: 0.12, tops: 1.6, phase: 0.6),
                            Hill(color: 0x141B3B, base: 0.09, height: 0.13, tops: 2.2, phase: 0.15),
                            Hill(color: 0x0B1026, base: 0.0, height: 0.09, tops: 1.2, phase: 0.45)]),
        SampleVideo(title: "Ocean Hours", seconds: 158, watched: 0.25,
                    sky: [0x4FA3D9, 0x78BBE5, 0xA2D2EE, 0xCDE7F5], sun: 0xFFF3C4,
                    sunX: 0.22, sunY: 0.58, sunRadius: 0.08,
                    hills: [Hill(color: 0x2F86C2, base: 0.31, height: 0.035, tops: 5, phase: 0),
                            Hill(color: 0x1F6AA6, base: 0.2, height: 0.04, tops: 6.5, phase: 0.3),
                            Hill(color: 0x144E80, base: 0.07, height: 0.05, tops: 4.2, phase: 0.6)]),
        SampleVideo(title: "Forest Trail", seconds: 245,
                    sky: [0xBCE2CD, 0xD5EED8, 0xECF7E2], sun: 0xFFF0B3,
                    sunX: 0.66, sunY: 0.56, sunRadius: 0.085,
                    hills: [Hill(color: 0x8CC79B, base: 0.36, height: 0.08, tops: 9, phase: 0.2, pointed: true),
                            Hill(color: 0x56A06E, base: 0.22, height: 0.12, tops: 1.8, phase: 0.35),
                            Hill(color: 0x2F7149, base: 0.11, height: 0.11, tops: 14, phase: 0.5, pointed: true),
                            Hill(color: 0x1D4B31, base: 0.0, height: 0.09, tops: 1.3, phase: 0.7)]),
        SampleVideo(title: "Golden Dunes", seconds: 107,
                    sky: [0xF08A4B, 0xF5A55E, 0xF9C179, 0xFCDB9C], sun: 0xFFF4D6,
                    sunX: 0.38, sunY: 0.5, sunRadius: 0.11,
                    hills: [Hill(color: 0xE39A55, base: 0.25, height: 0.1, tops: 1.1, phase: 0.6),
                            Hill(color: 0xC97B3A, base: 0.13, height: 0.11, tops: 1.5, phase: 0.3),
                            Hill(color: 0xA25C29, base: 0.0, height: 0.11, tops: 0.9, phase: 0.85)]),
    ]

    /// Draws the frame at `time`: the sun rises a little and the hills drift, nearer ones faster.
    func draw(in context: CGContext, at time: Double) {
        let width = Double(context.width)
        let height = Double(context.height)
        let progress = time / seconds
        // Even bands down to the tops of the farthest hills; the last one reaches the bottom.
        let horizon = (hills.first.map { $0.base + $0.height } ?? 0) * height
        let band = (height - horizon) / Double(sky.count)
        for (index, color) in sky.enumerated() {
            let top = height - band * Double(index)
            let bottom = index == sky.count - 1 ? 0 : top - band - 1
            context.setFillColor(Self.color(color))
            context.fill(CGRect(x: 0, y: bottom, width: width, height: top - bottom))
        }
        if stars {
            // The same scattered stars in every frame.
            var seed: UInt64 = 7
            func next() -> Double {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return Double(seed >> 11) / Double(1 << 53)
            }
            for _ in 0..<70 {
                let x = next() * width
                let y = height * (0.35 + 0.65 * next())
                let size = 1.5 + 2.5 * next()
                context.setFillColor(Self.color(0xFFFFFF, alpha: 0.35 + 0.6 * next()))
                context.fillEllipse(in: CGRect(x: x, y: y, width: size, height: size))
            }
        }
        let radius = sunRadius * height
        let center = CGPoint(x: sunX * width, y: (sunY + 0.05 * progress) * height)
        context.setFillColor(Self.color(sun, alpha: 0.18))
        context.fillEllipse(in: CGRect(x: center.x - radius * 1.6, y: center.y - radius * 1.6,
                                       width: radius * 3.2, height: radius * 3.2))
        context.setFillColor(Self.color(sun))
        context.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        for (index, hill) in hills.enumerated() {
            let drift = progress * 0.15 * Double(index + 1)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: 0))
            for step in 0...240 {
                let x = Double(step) / 240
                let turn = x * hill.tops + hill.phase + drift
                let rise: Double
                if hill.pointed {
                    // Tops with hollow sides, each a little taller or shorter than the next.
                    let top = turn.rounded(.down)
                    let size = 0.75 + 0.25 * abs(sin(top * 12.9898 + Double(index) * 78.233))
                    rise = size * pow(1 - 2 * abs(turn - top - 0.5), 1.5)
                } else {
                    rise = 0.5 + 0.5 * sin(2 * .pi * turn)
                }
                path.addLine(to: CGPoint(x: x * width, y: (hill.base + hill.height * rise) * height))
            }
            path.addLine(to: CGPoint(x: width, y: 0))
            path.closeSubpath()
            context.addPath(path)
            context.setFillColor(Self.color(hill.color))
            context.fillPath()
        }
        drawTitle(in: context, width: width, height: height)
    }

    /// The title, centred near the top, where the players' own controls leave the picture clear.
    private func drawTitle(in context: CGContext, width: Double, height: Double) {
        let size = height * 0.09
        guard let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) else { return }
        // White on a dark sky, the darkest hill's color on a light one.
        let isLightSky = Self.luminance(sky.first ?? 0) > 0.5
        let text = NSAttributedString(string: title, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String):
                Self.color(isLightSky ? hills.last?.color ?? 0 : 0xFFFFFF)
        ])
        let line = CTLineCreateWithAttributedString(text)
        let lineWidth = CTLineGetTypographicBounds(line, nil, nil, nil)
        context.saveGState()
        context.textMatrix = .identity
        if !isLightSky {
            context.setShadow(offset: CGSize(width: 0, height: -size * 0.04), blur: size * 0.25,
                              color: Self.color(0x000000, alpha: 0.35))
        }
        context.textPosition = CGPoint(x: (width - lineWidth) / 2, y: height * 0.8)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    /// Relative luminance, from 0 for black to 1 for white.
    private static func luminance(_ rgb: UInt32) -> Double {
        let linear = [rgb >> 16, rgb >> 8, rgb].map { channel -> Double in
            let value = Double(channel & 0xFF) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    /// Whether the first frame of the movie at `url` shows what `draw` paints: in small copies of
    /// both, no row differs much. Garbage from the encoder fills whole rows.
    func hasCleanFirstFrame(_ url: URL) async -> Bool {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let (width, height) = (64, 36)
        let small = CGRect(x: 0, y: 0, width: width, height: height)
        guard let frame = try? await generator.image(at: .zero).image,
              let picture = Self.bitmap(width: frame.width, height: frame.height, { draw(in: $0, at: 0) })?.makeImage(),
              let shown = Self.bitmap(width: width, height: height, { $0.draw(frame, in: small) }),
              let drawn = Self.bitmap(width: width, height: height, { $0.draw(picture, in: small) }),
              let shownBytes = shown.data?.assumingMemoryBound(to: UInt8.self),
              let drawnBytes = drawn.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        for row in 0..<height {
            var difference = 0
            for column in 0..<width {
                for channel in 0..<3 {
                    difference += abs(Int(shownBytes[row * shown.bytesPerRow + column * 4 + channel])
                                      - Int(drawnBytes[row * drawn.bytesPerRow + column * 4 + channel]))
                }
            }
            if difference / (width * 3) > 40 { return false }
        }
        return true
    }

    private static func bitmap(width: Int, height: Int, _ paint: (CGContext) -> Void) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .medium
        paint(context)
        return context
    }

    private static func color(_ rgb: UInt32, alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255,
                blue: Double(rgb & 0xFF) / 255, alpha: alpha)
    }
}
#endif
