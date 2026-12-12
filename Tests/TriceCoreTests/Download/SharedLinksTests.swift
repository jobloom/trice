import Foundation
import Testing
import UniformTypeIdentifiers
@testable import TriceCore

/// Share to Trice (#9, P2-13): the links another app shares go from the share extension to the app
/// in a URL of Trice's own scheme, which opens the download sheet with them.
@Suite struct SharedLinksTests {
    private let first = YouTubeLink("SkVqJ1SGeL0")!
    private let second = YouTubeLink("Fx7_q2Lr9aZ")!

    @Test func theLinksGoToTheAppInAURLOfItsOwnScheme() throws {
        let url = try #require(SharedLinks.url(for: [first, second]))
        #expect(url.absoluteString == "com.jobloom.trice://download?v=SkVqJ1SGeL0&v=Fx7_q2Lr9aZ")
        #expect(SharedLinks.links(in: url) == [first, second])
        #expect(SharedLinks.url(for: []) == nil, "nothing to download, nothing to open")
    }

    @Test func eachVideoComesOnceAndAtMostAPageOfThem() throws {
        let twice = try #require(URL(string: "com.jobloom.trice://download?v=SkVqJ1SGeL0&v=Fx7_q2Lr9aZ&v=SkVqJ1SGeL0"))
        #expect(SharedLinks.links(in: twice) == [first, second])
        let many = (0..<80).map { String(format: "video%06d", $0) }.compactMap(YouTubeLink.init)
        #expect(many.count == 80)
        let url = try #require(SharedLinks.url(for: many))
        #expect(SharedLinks.links(in: url) == Array(many.prefix(SharedLinks.limit)))
    }

    @Test(arguments: [
        "https://www.youtube.com/watch?v=SkVqJ1SGeL0",
        "com.jobloom.trice://download",
        "com.jobloom.trice://download?v=short&v=https://youtu.be/SkVqJ1SGeL0",
        "com.jobloom.trice://transfer?v=SkVqJ1SGeL0",
        "trice://download?v=SkVqJ1SGeL0",
        "file:///tmp/Weekend.trice",
    ])
    func anyOtherURLIsNotAShare(_ text: String) throws {
        #expect(SharedLinks.links(in: try #require(URL(string: text))) == nil)
    }

    /// Safari shares the page's address; YouTube a video's link, with text around it; other apps
    /// text with links in it. A lone word is not a video, nor is a file.
    @Test func findsTheLinksInWhatAnotherAppShares() throws {
        let page = try #require(URL(string: "https://m.youtube.com/watch?v=SkVqJ1SGeL0&feature=share"))
        #expect(SharedLinks.links(urls: [page], texts: ["Sunrise over the bay - YouTube"]) == [first])
        #expect(SharedLinks.links(urls: [], texts: ["Watch this: https://youtu.be/Fx7_q2Lr9aZ?si=abc and youtu.be/SkVqJ1SGeL0"])
                == [second, first])
        #expect(SharedLinks.links(urls: [page], texts: ["https://youtu.be/SkVqJ1SGeL0"]) == [first], "each video once")
        #expect(SharedLinks.links(urls: [], texts: ["Interesting"]).isEmpty)
        #expect(SharedLinks.links(urls: [], texts: ["SkVqJ1SGeL0"]).isEmpty)
        #expect(SharedLinks.links(urls: [URL(fileURLWithPath: "/tmp/watch?v=SkVqJ1SGeL0")], texts: []).isEmpty)
        #expect(SharedLinks.links(urls: [try #require(URL(string: "https://vimeo.com/76979871"))], texts: []).isEmpty)
    }

    /// What a share extension receives: items whose attachments are addresses or text, handed over
    /// in any of the ways apps do, and the text that came with them.
    @Test func readsTheItemsAShareExtensionReceives() async throws {
        let safari = NSExtensionItem()
        safari.attachments = [NSItemProvider(item: try #require(URL(string: "https://www.youtube.com/watch?v=SkVqJ1SGeL0")) as NSURL,
                                             typeIdentifier: UTType.url.identifier)]
        #expect(await SharedLinks.links(in: [safari]) == [first])

        let youTube = NSExtensionItem()
        youTube.attributedContentText = NSAttributedString(string: "Sunrise over the bay https://youtu.be/Fx7_q2Lr9aZ")
        youTube.attachments = [NSItemProvider(item: "https://youtu.be/SkVqJ1SGeL0?si=abc" as NSString,
                                              typeIdentifier: UTType.plainText.identifier)]
        #expect(await SharedLinks.links(in: [youTube]) == [second, first])

        let asData = NSExtensionItem()
        asData.attachments = [NSItemProvider(item: Data("https://youtu.be/Fx7_q2Lr9aZ".utf8) as NSData,
                                             typeIdentifier: UTType.url.identifier)]
        #expect(await SharedLinks.links(in: [asData]) == [second])

        let other = NSExtensionItem()
        other.attachments = [NSItemProvider(item: "Nothing to see here" as NSString, typeIdentifier: UTType.plainText.identifier)]
        #expect(await SharedLinks.links(in: [other]).isEmpty)
        #expect(await SharedLinks.links(in: []).isEmpty)
    }
}
