import Foundation
import Testing
import TriceCore
@testable import Trice

/// What a row says (#9, P1-10), on iPhone, iPad and Mac alike: lengths read "3:24", and "1:02:05"
/// from an hour on, after the artist and the folder; VoiceOver hears them in words.
@Suite struct RowTextTests {
    @Test func lengthsReadAsMinutesAndSeconds() {
        #expect(TimeSlider.time(204) == "3:24")
        #expect(TimeSlider.time(59) == "0:59")
        #expect(TimeSlider.time(600) == "10:00")
        #expect(TimeSlider.time(3725) == "1:02:05")
        #expect(TimeSlider.time(.nan) == "0:00")
    }

    @Test func aRowSaysTheArtistFolderLengthAndSize() throws {
        let song = try item(title: "Morning Song", duration: 204, channel: "Trice Band")
        let caption = VideoRow.caption(of: song, folderName: "Songs")
        #expect(caption.hasPrefix("Trice Band · Songs · 3:24 · "))
        #expect(caption == "Trice Band · Songs · 3:24 · " + ByteCountFormatter.string(fromByteCount: 3_300_000, countStyle: .file))
        let film = try item(title: "Film", duration: 3725, channel: nil)
        #expect(VideoRow.caption(of: film, folderName: nil).hasPrefix("1:02:05 · "))
        #expect(VideoRow.spokenDescription(of: song, isPlaying: false, isWatched: false, isMissing: false, folderName: "Songs")
                    .hasPrefix("Morning Song, Trice Band, Songs, 3 minutes, 24 seconds, "))
    }

    /// An item as the catalog stores it.
    private func item(title: String, duration: Double, channel: String?) throws -> Video {
        var entry: [String: Any] = ["id": UUID().uuidString, "title": title, "fileName": "item.m4a", "duration": duration,
                                    "byteCount": 3_300_000, "importedAt": 0, "position": 0]
        entry["channel"] = channel
        return try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: entry))
    }
}
