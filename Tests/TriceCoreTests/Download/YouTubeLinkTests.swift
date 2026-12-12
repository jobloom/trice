import Foundation
import Testing
@testable import TriceCore

@Suite struct YouTubeLinkTests {
    @Test(arguments: [
        "https://www.youtube.com/watch?v=SkVqJ1SGeL0",
        "https://youtube.com/watch?v=SkVqJ1SGeL0&t=42s&list=PL0000000000",
        "http://m.youtube.com/watch?feature=share&v=SkVqJ1SGeL0",
        "https://music.youtube.com/watch?v=SkVqJ1SGeL0",
        "https://youtu.be/SkVqJ1SGeL0?si=abc",
        "youtu.be/SkVqJ1SGeL0",
        "www.youtube.com/watch?v=SkVqJ1SGeL0",
        "https://www.youtube.com/shorts/SkVqJ1SGeL0",
        "https://www.youtube.com/embed/SkVqJ1SGeL0?start=3",
        "https://www.youtube-nocookie.com/embed/SkVqJ1SGeL0",
        "https://www.youtube.com/live/SkVqJ1SGeL0?feature=shared",
        "  SkVqJ1SGeL0\n",
    ])
    func acceptsVideoLinks(_ text: String) throws {
        let link = try #require(YouTubeLink(text))
        #expect(link.videoID == "SkVqJ1SGeL0")
        #expect(link.watchURL.absoluteString == "https://www.youtube.com/watch?v=SkVqJ1SGeL0")
    }

    @Test(arguments: [
        "", "hello", "https://www.youtube.com/playlist?list=PL0000000000",
        "https://www.youtube.com/@BlenderOfficial", "https://www.youtube.com/watch?v=short",
        "https://www.youtube.com/watch?v=SkVqJ1SGeL0x", "https://www.youtube.com/watch?v=SkVq%2F1SGeL0",
        "https://vimeo.com/76979871", "https://youtube.com.example.org/watch?v=SkVqJ1SGeL0",
        "ftp://www.youtube.com/watch?v=SkVqJ1SGeL0", "https://www.youtube.com/clip/UgkxAbCdEfGh",
        "file:///watch?v=SkVqJ1SGeL0",
    ])
    func rejectsEverythingElse(_ text: String) {
        #expect(YouTubeLink(text) == nil)
    }

    /// Several links pasted or dropped at once (#9, P1-7), in their order and each video once.
    @Test func findsEveryLinkInText() {
        let text = """
        Watch these: https://youtu.be/SkVqJ1SGeL0?si=abc, <https://www.youtube.com/watch?v=Fx7_q2Lr9aZ>
        and "music.youtube.com/watch?v=dQw4w9WgXcQ" (again https://www.youtube.com/watch?v=SkVqJ1SGeL0).
        Not https://vimeo.com/76979871 or https://www.youtube.com/playlist?list=PL0000000000.
        """
        #expect(YouTubeLink.all(in: text).map(\.videoID) == ["SkVqJ1SGeL0", "Fx7_q2Lr9aZ", "dQw4w9WgXcQ"])
        #expect(YouTubeLink.all(in: "https://youtu.be/SkVqJ1SGeL0\nhttps://youtu.be/Fx7_q2Lr9aZ\n").count == 2)
    }

    @Test func aBareVideoIDCountsOnlyAlone() {
        #expect(YouTubeLink.all(in: "  SkVqJ1SGeL0 ").map(\.videoID) == ["SkVqJ1SGeL0"])
        // "Interesting" has eleven letters, as a video ID does; in a sentence it is a word.
        #expect(YouTubeLink.all(in: "Interesting video at https://youtu.be/SkVqJ1SGeL0").map(\.videoID) == ["SkVqJ1SGeL0"])
        #expect(YouTubeLink.all(in: "Interesting things").isEmpty)
        #expect(YouTubeLink.all(in: "").isEmpty)
    }

    /// A drop or a paste: links to download, files to import, and what Trice can't add.
    @Test func sortsWhatADropOrAPasteBrings() throws {
        let link = try #require(URL(string: "https://www.youtube.com/watch?v=SkVqJ1SGeL0"))
        let file = URL(fileURLWithPath: "/tmp/Holiday.mp4")
        let other = try #require(URL(string: "https://vimeo.com/76979871"))
        // A browser's drag brings the address and its text: the video counts once.
        let dropped = Intake(urls: [link, file, other], texts: [link.absoluteString, "youtu.be/Fx7_q2Lr9aZ", "hello"])
        #expect(dropped.links.map(\.videoID) == ["SkVqJ1SGeL0", "Fx7_q2Lr9aZ"])
        #expect(dropped.files == [file])
        #expect(dropped.unusable == 2)
        #expect(!dropped.isEmpty)
        #expect(Intake(urls: [other], texts: ["no link here"]).isEmpty)
        #expect(YouTubeLink("SkVqJ1SGeL0")?.shortText == "youtu.be/SkVqJ1SGeL0")
    }
}
