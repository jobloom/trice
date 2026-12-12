import AVFoundation
import Foundation
import Testing
@testable import TriceCore

/// Even Loudness: integrated loudness measured as ITU-R BS.1770-4 does, checked against the values
/// the standard gives for sine tones, and the volume that brings a song down to YouTube's level.
@Suite struct LoudnessTests {
    /// Interleaved samples of a 997 Hz sine at `amplitude` of full scale, in each channel `on`.
    private func tone(amplitude: Double, seconds: Double, sampleRate: Double = 48_000, channels: Int = 2,
                      on: Set<Int> = [0, 1], frequency: Double = 997) -> [Float] {
        let frames = Int(seconds * sampleRate)
        var samples = [Float](repeating: 0, count: frames * channels)
        for frame in 0..<frames {
            let value = Float(amplitude * sin(2 * .pi * frequency * Double(frame) / sampleRate))
            for channel in on where channel < channels { samples[frame * channels + channel] = value }
        }
        return samples
    }

    private func loudness(_ samples: [Float], sampleRate: Double = 48_000, channels: Int = 2) -> Double? {
        var meter = LoudnessMeter(sampleRate: sampleRate, channels: channels)
        samples.withUnsafeBufferPointer { meter.add(interleaved: $0) }
        return meter.integratedLoudness
    }

    @Test func theKWeightingIsTheStandardsAt48kHz() {
        // ITU-R BS.1770-4, tables 1 and 2: the two stages' coefficients at 48 kHz.
        var filter = KWeighting(sampleRate: 48_000)
        // The response to an impulse starts with the product of the stages' b0, 1.53512485958697 × 1.
        let first = filter.process(1)
        #expect(abs(first - 1.53512485958697) < 1e-9)
        // At 997 Hz the filter adds about 0.69 dB, which the -0.691 in the loudness takes back.
        var sine = KWeighting(sampleRate: 48_000)
        var sum = 0.0
        let count = 48_000
        for index in 0..<(2 * count) {
            let output = sine.process(sin(2 * .pi * 997 * Double(index) / 48_000))
            if index >= count { sum += output * output }
        }
        let gain = 10 * log10(sum / Double(count) / 0.5)
        #expect(abs(gain - 0.691) < 0.01, "\(gain) dB")
    }

    @Test func sineTonesMeasureAsTheStandardSays() throws {
        // A full-scale 997 Hz sine in one channel is -3.01 LUFS; in both it is 0 LUFS.
        let one = try #require(loudness(tone(amplitude: 1, seconds: 3, on: [0])))
        #expect(abs(one - -3.01) < 0.05, "\(one)")
        let both = try #require(loudness(tone(amplitude: 1, seconds: 3)))
        #expect(abs(both - 0) < 0.05, "\(both)")
        // A quarter of full scale is 12.04 dB lower.
        let quarter = try #require(loudness(tone(amplitude: 0.25, seconds: 3)))
        #expect(abs(quarter - -12.04) < 0.05, "\(quarter)")
        // Mono counts its one channel once; the rate doesn't change the result.
        let mono = try #require(loudness(tone(amplitude: 1, seconds: 3, channels: 1, on: [0]), channels: 1))
        #expect(abs(mono - -3.01) < 0.05, "\(mono)")
        let cd = try #require(loudness(tone(amplitude: 0.25, seconds: 3, sampleRate: 44_100), sampleRate: 44_100))
        #expect(abs(cd - -12.04) < 0.1, "\(cd)")
    }

    @Test func silenceAndQuietPassagesAreGatedOut() throws {
        #expect(loudness([Float](repeating: 0, count: 96_000 * 3)) == nil, "silence has no loudness")
        #expect(loudness(tone(amplitude: 1, seconds: 0.2)) == nil, "shorter than a block")
        // Silence after a tone doesn't make it quieter: it is below the absolute gate. Only the
        // three blocks that end in it count, 75, 50 and 25% tone, which take the tone's 27 full
        // blocks down by 10 log10(28.5 / 30), 0.22 dB.
        let edge = -12.04 + 10 * log10(28.5 / 30)
        let withSilence = tone(amplitude: 0.25, seconds: 3) + [Float](repeating: 0, count: 96_000 * 6)
        let gated = try #require(loudness(withSilence))
        #expect(abs(gated - edge) < 0.05, "\(gated)")
        // A passage 30 dB quieter is under the relative gate, 10 LU below the rest.
        let withQuiet = tone(amplitude: 0.25, seconds: 3) + tone(amplitude: 0.25 / 31.6, seconds: 6)
        let relative = try #require(loudness(withQuiet))
        #expect(abs(relative - edge) < 0.05, "\(relative)")
    }

    @Test func surroundChannelsCountMoreAndTheLFENotAtAll() {
        #expect(LoudnessMeter.channelWeights(2) == [1, 1])
        #expect(LoudnessMeter.channelWeights(6) == [1, 1, 1, 0, 1.41, 1.41])
    }

    @Test func loudSongsAreTurnedDownAndQuietOnesKeepTheirLevel() {
        #expect(Loudness.gain(for: nil) == 1, "unknown")
        #expect(Loudness.gain(for: -14) == 1, "at the target")
        #expect(Loudness.gain(for: -20) == 1, "quieter: never made louder")
        #expect(abs(Loudness.gain(for: -8) - 0.5012) < 0.001, "6 dB over: half the amplitude")
        #expect(abs(Loudness.gain(for: 9) - 0.1) < 0.001, "at most 20 dB down")
        #expect(Loudness.gain(for: .nan) == 1 && Loudness.gain(for: -200) == 1, "impossible values are ignored")
        // YouTube's "content loudness 3.2 dB" is 3.2 dB over its reference: 69% volume, as its
        // "stats for nerds" shows.
        #expect(abs(Loudness.fromYouTube(3.2) - -10.8) < 1e-9)
        #expect(abs(Loudness.gain(for: Loudness.fromYouTube(3.2)) - 0.6918) < 0.001)
    }

    @Test func aFilesLoudnessIsMeasuredFromItsSound() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // An AAC file, as a download or an import is, at 44.1 kHz.
        let url = folder.appendingPathComponent("tone.m4a")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                                       AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000]
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let frames = AVAudioFrameCount(44_100 * 3)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
            buffer.frameLength = frames
            for channel in 0..<2 {
                let data = try #require(buffer.floatChannelData?[channel])
                for index in 0..<Int(frames) { data[index] = Float(0.25 * sin(2 * .pi * 997 * Double(index) / 44_100)) }
            }
            try file.write(from: buffer)
        }
        let measured = try #require(try await Loudness.measure(url))
        #expect(abs(measured - -12.04) < 0.5, "\(measured)")
        // A file without sound has no loudness.
        let movie = folder.appendingPathComponent("picture.mp4")
        try await SampleMedia.files.value.video.write(to: movie)
        #expect(try await Loudness.measure(movie) == nil)
    }
}
