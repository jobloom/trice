import AVFoundation
import Foundation

/// How loud an item is, and the volume that evens it out with the others: Even Loudness plays every
/// song at about the loudness YouTube plays it at.
///
/// Loudness is integrated loudness as ITU-R BS.1770-4 and EBU R 128 measure it, in LUFS. A YouTube
/// download keeps the loudness YouTube states for it; any other song is measured once, from
/// Trice's copy (`measure(_:)`).
public enum Loudness {
    /// The loudness songs are brought to: YouTube's reference level.
    public static let target = -14.0
    /// The most a song is turned down.
    public static let maximumReduction = 20.0

    /// YouTube states a video's loudness as how many decibels it is above its reference level,
    /// `loudnessDb`; this is that loudness in LUFS.
    public static func fromYouTube(_ loudnessDb: Double) -> Double { target + loudnessDb }

    /// `value` when it is a loudness a recording can have, from silence's -70 LUFS to 10 LUFS above
    /// full scale; otherwise nil.
    public static func validated(_ value: Double) -> Double? {
        value.isFinite && (-70...10).contains(value) ? value : nil
    }

    /// The volume, from 0 to 1, that brings an item of `loudness` down to the target, as YouTube
    /// does. A quieter item keeps its level: nothing is made louder, which could clip. 1 while the
    /// loudness is unknown.
    public static func gain(for loudness: Double?) -> Float {
        guard let loudness = loudness.flatMap(validated) else { return 1 }
        let reduction = min(maximumReduction, max(0, loudness - target))
        return Float(pow(10, -reduction / 20))
    }

    /// Measures the integrated loudness of the first sound track in `url`, decoded at 48 kHz in
    /// stereo, on a background thread. Nil when the file has no sound or it is silent.
    public static func measure(_ url: URL) async throws -> Double? {
        try await Task.detached(priority: .utility) { try await measureHere(url) }.value
    }

    private static func measureHere(_ url: URL) async throws -> Double? {
        let asset = AVURLAsset(url: url)
        // AVFoundation's own `load(.tracks)`, whose continuation is in its Swift overlay, rather than
        // the imported `loadTracks(withMediaType:)`, whose continuation the compiler makes in this
        // module: measuring with that one crashed the Mac test host on macOS 15, resuming it from
        // AVFoundation's completion queue.
        guard let track = try await asset.load(.tracks).first(where: { $0.mediaType == .audio }) else { return nil }
        let reader = try AVAssetReader(asset: asset)
        let rate = 48_000.0, channels = 2
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? LibraryError.invalidVideo }
        var meter = LoudnessMeter(sampleRate: rate, channels: channels)
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            samples.removeAll(keepingCapacity: true)
            samples.append(contentsOf: repeatElement(0, count: count))
            let status = samples.withUnsafeMutableBytes { bytes in
                guard let base = bytes.baseAddress else { return kCMBlockBufferBadCustomBlockSourceErr }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: base)
            }
            guard status == kCMBlockBufferNoErr else { continue }
            samples.withUnsafeBufferPointer { meter.add(interleaved: $0) }
        }
        guard reader.status == .completed else {
            reader.cancelReading()
            throw reader.error ?? LibraryError.invalidVideo
        }
        return meter.integratedLoudness
    }
}

/// Integrated loudness of a recording, as ITU-R BS.1770-4 measures it: each channel K-weighted
/// (a high shelf, then a high pass), its mean square taken over blocks of 400 ms that overlap by
/// 75%, and the blocks gated, first at -70 LUFS and then 10 LU below the loudness of what is left.
/// Samples come in interleaved, as many at a time as there are; the left and right channels, and
/// the centre, count once, the surround channels 1.41 times (`channelWeights`).
public struct LoudnessMeter: Sendable {
    public let sampleRate: Double
    public let channels: Int
    private var filters: [KWeighting]
    private let weights: [Double]
    /// Samples per 100 ms step.
    private let stepLength: Int
    /// The weighted sum of squares of each finished step of 100 ms.
    private var steps: [Double] = []
    private var stepSum = 0.0
    private var stepCount = 0

    public init(sampleRate: Double, channels: Int) {
        self.sampleRate = sampleRate
        self.channels = max(1, channels)
        filters = Array(repeating: KWeighting(sampleRate: sampleRate), count: max(1, channels))
        weights = Self.channelWeights(max(1, channels))
        stepLength = max(1, Int((sampleRate / 10).rounded()))
    }

    /// The weight of each channel, in the order of 5.1 (left, right, centre, LFE, left surround,
    /// right surround). The LFE channel doesn't count.
    static func channelWeights(_ count: Int) -> [Double] {
        guard count > 3 else { return Array(repeating: 1, count: count) }
        let surround: [Double] = [1, 1, 1, 0, 1.41, 1.41]
        return (0..<count).map { $0 < surround.count ? surround[$0] : 1 }
    }

    public mutating func add(interleaved samples: UnsafeBufferPointer<Float>) {
        let frames = samples.count / channels
        var index = 0
        for _ in 0..<frames {
            var sum = 0.0
            for channel in 0..<channels {
                let filtered = filters[channel].process(Double(samples[index]))
                sum += weights[channel] * filtered * filtered
                index += 1
            }
            stepSum += sum
            stepCount += 1
            if stepCount == stepLength {
                steps.append(stepSum)
                stepSum = 0
                stepCount = 0
            }
        }
    }

    /// The integrated loudness so far, in LUFS; nil while no block is louder than -70 LUFS.
    public var integratedLoudness: Double? {
        guard steps.count >= 4 else { return nil }
        let blockLength = Double(stepLength * 4)
        // Each block's mean square, over four steps of 100 ms.
        var blocks: [Double] = []
        blocks.reserveCapacity(steps.count - 3)
        var running = steps[0..<4].reduce(0, +)
        blocks.append(running / blockLength)
        for index in 4..<steps.count {
            running += steps[index] - steps[index - 4]
            blocks.append(max(0, running) / blockLength)
        }
        func loudness(_ meanSquare: Double) -> Double { -0.691 + 10 * log10(meanSquare) }
        let absolute = blocks.filter { $0 > 0 && loudness($0) > -70 }
        guard !absolute.isEmpty else { return nil }
        let relativeGate = loudness(absolute.reduce(0, +) / Double(absolute.count)) - 10
        let gated = absolute.filter { loudness($0) > relativeGate }
        guard !gated.isEmpty else { return nil }
        return loudness(gated.reduce(0, +) / Double(gated.count))
    }
}

/// BS.1770's K-weighting for one channel: the high shelf of the head's effect, then the revised
/// low-frequency B-curve high pass, each a biquad, with coefficients for any sample rate made from
/// the filters' analog prototypes. At 48 kHz they are the ones the standard lists.
struct KWeighting: Sendable {
    private var shelf: Biquad
    private var highPass: Biquad

    init(sampleRate: Double) {
        // The shelf: +4 dB above about 1.7 kHz.
        var f0 = 1681.974450955533
        let gain = 3.999843853973347
        var q = 0.7071752369554196
        var k = tan(Double.pi * f0 / sampleRate)
        let vh = pow(10, gain / 20)
        let vb = pow(vh, 0.4996667741545416)
        var a0 = 1 + k / q + k * k
        shelf = Biquad(b0: (vh + vb * k / q + k * k) / a0, b1: 2 * (k * k - vh) / a0, b2: (vh - vb * k / q + k * k) / a0,
                       a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
        // The high pass, at about 38 Hz.
        f0 = 38.13547087602444
        q = 0.5003270373238773
        k = tan(Double.pi * f0 / sampleRate)
        a0 = 1 + k / q + k * k
        highPass = Biquad(b0: 1, b1: -2, b2: 1, a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
    }

    mutating func process(_ sample: Double) -> Double { highPass.process(shelf.process(sample)) }
}

/// A second-order filter in direct form II transposed.
struct Biquad: Sendable {
    let b0, b1, b2, a1, a2: Double
    private var z1 = 0.0, z2 = 0.0

    init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        self.b0 = b0
        self.b1 = b1
        self.b2 = b2
        self.a1 = a1
        self.a2 = a2
    }

    mutating func process(_ input: Double) -> Double {
        let output = b0 * input + z1
        z1 = b1 * input - a1 * output + z2
        z2 = b2 * input - a2 * output
        return output
    }
}
