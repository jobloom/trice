import Foundation
import Testing
@testable import TriceCore

/// Clean music titles (#9, P2-6): what Trice suggests for a music video's YouTube title.
@Suite struct MusicTitleTests {
    struct Case: CustomTestStringConvertible, Sendable {
        let youTube: String
        let channel: String?
        let title: String
        let artist: String?
        var testDescription: String { youTube }
    }

    @Test(arguments: [
        Case(youTube: "Artist - Song (Official Video) [4K]", channel: "ArtistVEVO", title: "Song", artist: "Artist"),
        Case(youTube: "Rick Astley - Never Gonna Give You Up (Official Music Video)", channel: "Rick Astley",
             title: "Never Gonna Give You Up", artist: "Rick Astley"),
        Case(youTube: "Artist – Song (feat. Other) [Official Lyric Video]", channel: nil,
             title: "Song (feat. Other)", artist: "Artist"),
        Case(youTube: "Artist - Song | Official Video", channel: nil, title: "Song", artist: "Artist"),
        Case(youTube: "Artist - Song - Official Music Video", channel: nil, title: "Song", artist: "Artist"),
        Case(youTube: "Artist \"Song\" (Official Video)", channel: nil, title: "Song", artist: "Artist"),
        Case(youTube: "Artist - Song (Live at Wembley)", channel: nil, title: "Song (Live at Wembley)", artist: "Artist"),
        Case(youTube: "Artist - Song (Taylor's Version)", channel: nil, title: "Song (Taylor's Version)", artist: "Artist"),
        Case(youTube: "Artist - Song (Remix)", channel: nil, title: "Song (Remix)", artist: "Artist"),
        Case(youTube: "Jay-Z - Song", channel: nil, title: "Song", artist: "Jay-Z"),
        Case(youTube: "Song - Artist", channel: "Artist", title: "Song", artist: "Artist"),
        Case(youTube: "Song Title (Official Audio)", channel: "AdeleVEVO", title: "Song Title", artist: "Adele"),
        Case(youTube: "Song Title", channel: "Some Artist - Topic", title: "Song Title", artist: "Some Artist"),
        Case(youTube: "Song", channel: "TaylorSwiftVEVO", title: "Song", artist: "Taylor Swift"),
        Case(youTube: "Artist - Song [HD] [Lyrics]", channel: nil, title: "Song", artist: "Artist"),
        Case(youTube: "Artist - Song (Video Oficial)", channel: nil, title: "Song", artist: "Artist"),
        Case(youTube: "Artist - Song 【MV】", channel: nil, title: "Song", artist: "Artist"),
        Case(youTube: "ARTIST - SONG (OFFICIAL VIDEO)", channel: nil, title: "SONG", artist: "ARTIST"),
        Case(youTube: "Artist - Song (Official Video 2019)", channel: nil, title: "Song", artist: "Artist"),
        Case(youTube: "  Artist  -  Song   (Official Video) ", channel: nil, title: "Song", artist: "Artist"),
        Case(youTube: "Artist ft. Other - Song", channel: nil, title: "Song", artist: "Artist ft. Other"),
        Case(youTube: "A walk through the old town", channel: "Some Vlogger", title: "A walk through the old town",
             artist: "Some Vlogger"),
        Case(youTube: "(Official Video)", channel: nil, title: "(Official Video)", artist: nil),
    ])
    func cleansTheTitle(_ example: Case) {
        let cleaned = MusicTitle(cleaning: example.youTube, channel: example.channel)
        #expect(cleaned.title == example.title)
        #expect(cleaned.artist == example.artist)
    }

    @Test func aTitleAlreadyCleanHasNothingToSuggest() {
        let cleaned = MusicTitle(cleaning: "Song", channel: "Artist")
        #expect(!cleaned.differs(fromTitle: "Song", artist: "Artist"))
        #expect(cleaned.differs(fromTitle: "Artist - Song (Official Video)", artist: "ArtistVEVO"))
        #expect(cleaned.differs(fromTitle: "Song", artist: nil), "the artist is new")
    }

    @Test func noiseIsOnlyWhatDescribesTheUpload() {
        for noise in ["Official Video", "4K", "Lyrics", "Official Audio 2019", "M/V", "HD", "Official Music Video"] {
            #expect(MusicTitle.isNoise(noise), "\(noise)")
        }
        for kept in ["feat. Other", "Live", "Remix", "Taylor's Version", "Acoustic", "2019", "Explicit", "Music"] {
            #expect(!MusicTitle.isNoise(kept), "\(kept)")
        }
    }
}
