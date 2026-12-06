import Foundation
import Testing
@testable import TriceCore

/// Player answers in `Fixtures/YouTube`. `player-bot-check.json` is an answer YouTube really sent
/// (identifiers replaced); the others follow the same answer shape with invented videos, and
/// their stream addresses point at `sn-fixture.googlevideo.com`, which no test contacts.
enum Fixture {
    static func data(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/YouTube"))
        return try Data(contentsOf: url)
    }

    static func verdict(_ name: String, videoID: String, client: InnerTubeClient = .visionOS,
                        receivedAt: Date = Date(timeIntervalSince1970: 1_765_034_460)) throws -> PlayerVerdict {
        PlayerAnswer.read(try data(name), videoID: videoID, client: client, receivedAt: receivedAt)
    }

    static func answer(_ name: String, videoID: String, client: InnerTubeClient = .visionOS) throws -> PlayerAnswer {
        guard case let .playable(answer) = try verdict(name, videoID: videoID, client: client) else {
            Issue.record("\(name) is not playable")
            throw CancellationError()
        }
        return answer
    }

    /// The fixture as a mutable JSON object, for tests that adjust one field.
    static func object(_ name: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data(name)) as? [String: Any])
    }

    static let okVideo = "Fx7_q2Lr9aZ"
    static let hdrVideo = "Hd60_Dub-1x"
    static let kidsVideo = "Kids_Song_7"
}

extension PlayerVerdict {
    var refusal: DownloadError? {
        switch self {
        case let .refused(error): error
        case .playable, .clientRefused: nil
        }
    }

    var clientRefusal: DownloadError? {
        if case let .clientRefused(error) = self { return error }
        return nil
    }
}
