import Foundation
import Testing
@testable import TriceCore

@Suite struct PlayerAnswerTests {
    @Test func readsTitleLengthAndEveryStreamWithAPlainAddress() throws {
        let received = Date(timeIntervalSince1970: 1_765_034_460)
        let answer = try Fixture.answer("player-ok", videoID: Fixture.okVideo)
        #expect(answer.title == "Llamas at dawn (fixture)")
        #expect(answer.author == "Trice fixtures")
        #expect(answer.duration == 150)
        #expect(answer.client == .visionOS)
        #expect(answer.availableAt == received)
        #expect(answer.expiresAt == received.addingTimeInterval(21_540))
        // 26 entries: the dynamic-range-compressed copy of itag 140 is left out.
        #expect(answer.formats.count == 25)
        let muxed = try #require(answer.formats.first { $0.itag == 18 })
        #expect(muxed.kind == .muxed && muxed.videoCodec == .h264 && muxed.audioCodec == .aac)
        let uhd = try #require(answer.formats.first { $0.itag == 401 })
        #expect(uhd.kind == .video && uhd.videoCodec == .av1 && uhd.resolution == 2160 && uhd.fps == 25 && !uhd.isHDR)
        #expect(uhd.contentLength == 183_830_850)
        #expect(uhd.url.host == "rr3---sn-fixture.googlevideo.com")
        let aac = try #require(answer.formats.first { $0.itag == 140 })
        #expect(aac.kind == .audio && aac.audioCodec == .aac && aac.videoCodec == nil && aac.audioTrack == nil)
        // The loudness YouTube states for the sound, which Even Loudness plays by; a picture has none.
        #expect(aac.loudnessDb == -3.2 && muxed.loudnessDb == -3.2 && uhd.loudnessDb == nil)
        #expect(answer.formats.first { $0.itag == 313 }?.mimeType == "video/webm")
        #expect(answer.formats.first { $0.itag == 251 }?.audioCodec == .opus)
    }

    @Test func readsHDRAndDubbedTracks() throws {
        let answer = try Fixture.answer("player-hdr-dubbed", videoID: Fixture.hdrVideo)
        let hdr = try #require(answer.formats.first { $0.itag == 701 })
        #expect(hdr.isHDR && hdr.fps == 60 && hdr.videoCodec == .av1)
        #expect(answer.formats.first { $0.itag == 401 }?.isHDR == false)
        let tracks = answer.formats.compactMap(\.audioTrack)
        #expect(Set(tracks.map(\.id)) == ["en-US.4", "de-DE.3"])
        #expect(tracks.first { $0.id == "en-US.4" }?.isOriginal == true)
        #expect(tracks.first { $0.id == "de-DE.3" }?.isDefault == true)
    }

    @Test func protectedVideosAreRefusedBeforeAnythingElse() throws {
        #expect(try Fixture.verdict("player-drm", videoID: "Drm_Movie_0").refusal == .drmProtected)
        #expect(try Fixture.verdict("player-payment", videoID: "Paid_Film_0").refusal == .drmProtected)
        #expect(try Fixture.verdict("player-premium", videoID: "Premium_Mx0").refusal == .drmProtected)

        // One protected stream in an otherwise ordinary answer is enough to refuse the video,
        // whatever the type of the field that says so.
        for mark in ["drmFamilies", "licenseInfos", "drmParams", "licenseObject", "drmParamsList", "nested", "otherLicense"] {
            var object = try Fixture.object("player-ok")
            var streaming = try #require(object["streamingData"] as? [String: Any])
            switch mark {
            case "drmFamilies":
                var adaptive = try #require(streaming["adaptiveFormats"] as? [[String: Any]])
                adaptive[3]["drmFamilies"] = ["WIDEVINE"]
                streaming["adaptiveFormats"] = adaptive
            case "licenseInfos":
                streaming["licenseInfos"] = [["drmFamily": "FAIRPLAY", "url": "https://example.invalid/fps"]]
            case "licenseObject":
                streaming["licenseInfos"] = ["widevine": "https://example.invalid/wv"]
            case "drmParamsList":
                streaming["drmParams"] = ["FIXTURE"]
            case "nested":
                var adaptive = try #require(streaming["adaptiveFormats"] as? [[String: Any]])
                adaptive[0]["protection"] = ["drmTrackType": "DRM_TRACK_TYPE_HD"]
                streaming["adaptiveFormats"] = adaptive
            case "otherLicense":
                streaming["playreadyLicenseUrl"] = "https://example.invalid/pr"
            default:
                streaming["drmParams"] = "FIXTURE"
            }
            object["streamingData"] = streaming
            let data = try JSONSerialization.data(withJSONObject: object)
            let verdict = PlayerAnswer.read(data, videoID: Fixture.okVideo, client: .visionOS, receivedAt: Date())
            #expect(verdict.refusal == .drmProtected, "\(mark)")
        }
        // Fields that say there is no DRM, or are empty, are not a sign of it.
        var object = try Fixture.object("player-ok")
        var streaming = try #require(object["streamingData"] as? [String: Any])
        streaming["drmFree"] = false
        streaming["licenseInfos"] = []
        object["streamingData"] = streaming
        let clear = PlayerAnswer.read(try JSONSerialization.data(withJSONObject: object), videoID: Fixture.okVideo,
                                      client: .visionOS, receivedAt: Date())
        #expect(clear.refusal == nil)
    }

    @Test func everyGateIsFinal() throws {
        let cases: [(String, DownloadError)] = [
            ("player-bot-check", .botCheck),
            ("player-private", .privateVideo),
            ("player-age", .ageRestricted),
            ("player-region", .regionBlocked),
            ("player-members", .membersOnly),
            ("player-content-check", .contentWarning),
            ("player-live", .liveStream),
            ("player-cipher-only", .extractionChanged(detail: "Stream addresses are enciphered for the VISIONOS client.")),
            ("player-sabr-only", .extractionChanged(detail: "Only SABR streaming is offered.")),
        ]
        for (name, expected) in cases {
            let videoID = name == "player-live" ? "Live_Now_00" : Fixture.okVideo
            #expect(try Fixture.verdict(name, videoID: videoID).refusal == expected, "\(name)")
        }
    }

    @Test func onlyARefusalWithoutAReasonMayBeAskedOfAnotherClient() throws {
        #expect(try Fixture.verdict("player-kids-visionos", videoID: Fixture.kidsVideo).clientRefusal
            == .unavailable(reason: "Video unavailable"))
        #expect(try Fixture.verdict("player-removed", videoID: "Removed_000").refusal
            == .unavailable(reason: "This video has been removed by the uploader"))
        func verdict(_ playability: String) -> PlayerVerdict {
            PlayerAnswer.read(Data(#"{"playabilityStatus":\#(playability)}"#.utf8), videoID: "Abc_def-123",
                              client: .visionOS, receivedAt: Date())
        }
        #expect(verdict(#"{"status":"UNPLAYABLE","reason":"The following content is not available on this app.","messages":["Watch this content on the latest version of YouTube."]}"#)
            .clientRefusal == .unavailable(reason: "The following content is not available on this app."))
        #expect(verdict(#"{"status":"ERROR"}"#).clientRefusal == .unavailable(reason: nil))
        // Any further reason is final, and so is any gate, however it is worded.
        #expect(verdict(#"{"status":"UNPLAYABLE","reason":"Video unavailable","messages":["This video has been removed for violating YouTube's Terms of Service."]}"#)
            .refusal == .unavailable(reason: "Video unavailable"))
        #expect(verdict(#"{"status":"UNPLAYABLE","reason":"Sign in to view this video."}"#).refusal == .signInRequired)
        #expect(verdict(#"{"status":"ERROR","reason":"You must be signed in to watch this."}"#).refusal == .signInRequired)
    }

    @Test func answersThatPlayButMarkTheVideoForAdultsAreRefused() throws {
        for mark in ["isFamilySafe", "desktopLegacyAgeGateReason"] {
            var object = try Fixture.object("player-ok")
            if mark == "isFamilySafe" {
                var microformat = try #require(object["microformat"] as? [String: Any])
                var renderer = try #require(microformat["playerMicroformatRenderer"] as? [String: Any])
                renderer["isFamilySafe"] = false
                microformat["playerMicroformatRenderer"] = renderer
                object["microformat"] = microformat
            } else {
                var playability = try #require(object["playabilityStatus"] as? [String: Any])
                playability["desktopLegacyAgeGateReason"] = 1
                object["playabilityStatus"] = playability
            }
            let data = try JSONSerialization.data(withJSONObject: object)
            #expect(PlayerAnswer.read(data, videoID: Fixture.okVideo, client: .visionOS, receivedAt: Date()).refusal
                == .ageRestricted, "\(mark)")
        }
    }

    @Test func moreStatusesAndReasons() {
        func verdict(_ playability: String, details: String = "") -> PlayerVerdict {
            let json = #"{"playabilityStatus":\#(playability)\#(details)}"#
            return PlayerAnswer.read(Data(json.utf8), videoID: "Abc_def-123", client: .visionOS, receivedAt: Date())
        }
        #expect(verdict(#"{"status":"LOGIN_REQUIRED","reason":"Please sign in"}"#).refusal == .signInRequired)
        #expect(verdict(#"{"status":"LOGIN_REQUIRED","errorScreen":{"playerCaptchaViewModel":{}}}"#).refusal == .botCheck)
        #expect(verdict(#"{"status":"AGE_VERIFICATION_REQUIRED"}"#).refusal == .ageRestricted)
        #expect(verdict(#"{"status":"AGE_CHECK_REQUIRED"}"#).refusal == .ageRestricted)
        #expect(verdict(#"{"status":"LIVE_STREAM_OFFLINE","reason":"Premieres in 2 hours"}"#).refusal == .liveStream)
        #expect(verdict(#"{"status":"UNPLAYABLE","reason":"This content isn’t available, try again later."}"#).refusal
            == .rateLimited)
        #expect(verdict(#"{"status":"ERROR","reason":"This video is private."}"#).refusal == .privateVideo)
        #expect(verdict(#"{"status":"UNPLAYABLE","reason":"This live event will begin in 3 days."}"#).refusal == .liveStream)
        #expect(verdict(#"{"status":"SOMETHING_NEW"}"#).refusal == .extractionChanged(detail: "Unknown playability status SOMETHING_NEW."))
        #expect(verdict(#"{"status":"OK"}"#, details: #","videoDetails":{"videoId":"Other_vid_1"}"#).refusal
            == .extractionChanged(detail: "The player answer is for another video."))
        #expect(verdict(#"{"status":"OK"}"#, details: #","videoDetails":{"videoId":"Abc_def-123","isUpcoming":true}"#).refusal
            == .liveStream)
        #expect(verdict(#"{"status":"OK"}"#, details: #","videoDetails":{"videoId":"Abc_def-123"}"#).refusal
            == .extractionChanged(detail: "The player answer has no streaming data."))
        let notJSON = PlayerAnswer.read(Data("<html>".utf8), videoID: "Abc_def-123", client: .visionOS, receivedAt: Date())
        #expect(notJSON.refusal == .extractionChanged(detail: "The player answer is not a JSON object."))
    }

    @Test func upscaledDamagedLiveAndFragmentedStreamsAreLeftOut() throws {
        var object = try Fixture.object("player-ok")
        var streaming = try #require(object["streamingData"] as? [String: Any])
        var adaptive = try #require(streaming["adaptiveFormats"] as? [[String: Any]])
        let address = try #require(adaptive[0]["url"] as? String)
        adaptive[0]["url"] = address + "&xtags=sr%3D1"            // 401: an upscaled copy
        adaptive[2]["approxDurationMs"] = "30000"                // 400: much shorter than the video
        adaptive[4]["targetDurationSec"] = 5                     // 399: a live stream's adaptive format
        adaptive[5]["type"] = "FORMAT_STREAM_TYPE_OTF"           // 137: delivered as open-ended fragments
        streaming["adaptiveFormats"] = adaptive
        object["streamingData"] = streaming
        let data = try JSONSerialization.data(withJSONObject: object)
        guard case let .playable(answer) = PlayerAnswer.read(data, videoID: Fixture.okVideo, client: .visionOS,
                                                             receivedAt: Date()) else {
            Issue.record("not playable")
            return
        }
        #expect(Set(answer.formats.map(\.itag)).isDisjoint(with: [401, 400, 399, 137]))
        #expect(answer.formats.count == 21)
    }

    @Test func prerollAdsDelayTheStreams() throws {
        var object = try Fixture.object("player-ok")
        object["adPlacements"] = [
            ["adPlacementRenderer": ["config": ["adPlacementConfig": ["kind": "AD_PLACEMENT_KIND_START"]],
                                     "renderer": ["instreamVideoAdRenderer": ["playerVars": "length_seconds=15&video_id=AdFixture01"]]]],
            ["adPlacementRenderer": ["config": ["adPlacementConfig": ["kind": "AD_PLACEMENT_KIND_MILLISECONDS"]],
                                     "renderer": ["instreamVideoAdRenderer": ["playerVars": "length_seconds=30"]]]],
        ]
        object["adSlots"] = [
            ["adSlotRenderer": ["adSlotMetadata": ["triggerEvent": "SLOT_TRIGGER_EVENT_BEFORE_CONTENT"],
                                "fulfillmentContent": ["fulfilledLayout": ["playerBytesAdLayoutRenderer": ["renderingContent": [
                                    "instreamVideoAdRenderer": ["skipOffsetMilliseconds": 5000, "playerVars": "length_seconds=60"],
                                ]]]]]],
        ]
        let received = Date(timeIntervalSince1970: 1_765_034_460)
        let data = try JSONSerialization.data(withJSONObject: object)
        guard case let .playable(answer) = PlayerAnswer.read(data, videoID: Fixture.okVideo, client: .visionOS,
                                                             receivedAt: received) else {
            Issue.record("not playable")
            return
        }
        // 15 s of the preroll ad, plus 5 s until the skippable one may be skipped; the mid-roll does not count.
        #expect(answer.availableAt == received.addingTimeInterval(20))
    }

    @Test func theThumbnailIsTheLargestJPEGOnYouTubesImageHosts() throws {
        // The fixture lists five sizes and a WebP copy of the largest: the largest JPEG is taken.
        let answer = try Fixture.answer("player-ok", videoID: Fixture.okVideo)
        #expect(answer.thumbnail?.absoluteString == "https://i.ytimg.com/vi/Fx7_q2Lr9aZ/maxresdefault.jpg")
        func thumbnail(_ entries: [[String: Any]]) throws -> URL? {
            var object = try Fixture.object("player-ok")
            var details = try #require(object["videoDetails"] as? [String: Any])
            details["thumbnail"] = ["thumbnails": entries]
            object["videoDetails"] = details
            let data = try JSONSerialization.data(withJSONObject: object)
            guard case let .playable(answer) = PlayerAnswer.read(data, videoID: Fixture.okVideo, client: .visionOS,
                                                                 receivedAt: Date()) else {
                Issue.record("not playable")
                return nil
            }
            return answer.thumbnail
        }
        // Wider than 1280, on another host, over HTTP or not a JPEG: left out.
        let mixed: [[String: Any]] = [
            ["url": "https://i.ytimg.com/vi/Fx7_q2Lr9aZ/hqdefault.jpg?sqp=-oaymwEc&rs=AOn4CLC", "width": 480, "height": 360],
            ["url": "https://i.ytimg.com/vi/Fx7_q2Lr9aZ/large.jpg", "width": 1920, "height": 1080],
            ["url": "https://images.example.com/vi/Fx7_q2Lr9aZ/sddefault.jpg", "width": 640, "height": 480],
            ["url": "https://i.ytimg.com.example.com/vi/Fx7_q2Lr9aZ/sddefault.jpg", "width": 640, "height": 480],
            ["url": "http://i.ytimg.com/vi/Fx7_q2Lr9aZ/sddefault.jpg", "width": 640, "height": 480],
            ["url": "https://i.ytimg.com/vi_webp/Fx7_q2Lr9aZ/sddefault.webp", "width": 640, "height": 480],
        ]
        #expect(try thumbnail(mixed)?.absoluteString
            == "https://i.ytimg.com/vi/Fx7_q2Lr9aZ/hqdefault.jpg?sqp=-oaymwEc&rs=AOn4CLC")
        // Only wider ones: the narrowest of them.
        #expect(try thumbnail([["url": "https://i.ytimg.com/vi/Fx7_q2Lr9aZ/a.jpg", "width": 2560],
                               ["url": "https://yt3.ggpht.com/b.jpg", "width": 1920]])?.host == "yt3.ggpht.com")
        #expect(try thumbnail([]) == nil)
        #expect(try thumbnail([["url": "https://example.com/a.jpg", "width": 640]]) == nil)
        #expect(try Fixture.answer("player-kids-producer", videoID: Fixture.kidsVideo, client: .iOSProducer).thumbnail?
            .lastPathComponent == "hqdefault.jpg")
    }

    @Test func thumbnailsComeOnlyFromYouTubesImageHostsOverHTTPS() throws {
        for address in ["https://i.ytimg.com/vi/x/hqdefault.jpg", "https://i9.ytimg.com/vi/x/hqdefault.jpg",
                        "https://yt3.ggpht.com/a.jpg", "https://ytimg.com/a.jpg", "HTTPS://I.YTIMG.COM/a.jpg"] {
            #expect(PlayerAnswer.isThumbnailAddress(try #require(URL(string: address))), "\(address)")
        }
        for address in ["http://i.ytimg.com/vi/x/hqdefault.jpg", "https://i.ytimg.com.example.com/a.jpg",
                        "https://notytimg.com/a.jpg", "https://user:secret@i.ytimg.com/a.jpg", "file:///i.ytimg.com/a.jpg",
                        "https://example.com/i.ytimg.com/a.jpg", "https://i.ytimg.com@example.com/a.jpg"] {
            #expect(!PlayerAnswer.isThumbnailAddress(try #require(URL(string: address))), "\(address)")
        }
    }

    @Test func visitorIDsAreReadOnlyWhenPlausible() throws {
        // The real bot-check answer issues one, as YouTube does for a request without it.
        #expect(PlayerAnswer.visitorData(in: try Fixture.data("player-bot-check")) == "FIXTURE_VISITOR")
        #expect(PlayerAnswer.visitorData(in: Data(#"{"responseContext":{"visitorData":"CgtGTFhtQ1Jq%3D%3D"}}"#.utf8))
            == "CgtGTFhtQ1Jq%3D%3D")
        for broken in [#"{"responseContext":{}}"#, #"{"responseContext":{"visitorData":""}}"#,
                       #"{"responseContext":{"visitorData":"two words"}}"#,
                       #"{"responseContext":{"visitorData":"line\r\nX-Other: 1"}}"#,
                       #"{"responseContext":{"visitorData":42}}"#, "not json"] {
            #expect(PlayerAnswer.visitorData(in: Data(broken.utf8)) == nil, "\(broken)")
        }
        let long = String(repeating: "A", count: 1025)
        #expect(PlayerAnswer.visitorData(in: Data(#"{"responseContext":{"visitorData":"\#(long)"}}"#.utf8)) == nil)
    }

    @Test func aVisitorIDTravelsOnlyInItsHeader() throws {
        let plain = InnerTubeClient.visionOS.playerRequest(videoID: "SkVqJ1SGeL0")
        let visiting = InnerTubeClient.visionOS.playerRequest(videoID: "SkVqJ1SGeL0", visitorData: "CgtGTFhtQ1Jq%3D%3D")
        #expect(visiting.value(forHTTPHeaderField: "X-Goog-Visitor-Id") == "CgtGTFhtQ1Jq%3D%3D")
        #expect(visiting.httpShouldHandleCookies == false)
        #expect(visiting.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(visiting.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(visiting.httpBody == plain.httpBody)
    }

    @Test func playerRequestCarriesNoIdentityOrConfirmations() throws {
        let request = InnerTubeClient.visionOS.playerRequest(videoID: "SkVqJ1SGeL0")
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")
        #expect(request.httpShouldHandleCookies == false)
        #expect(request.value(forHTTPHeaderField: "X-YouTube-Client-Name") == "101")
        #expect(request.value(forHTTPHeaderField: "X-YouTube-Client-Version") == "1.02")
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "X-Goog-Visitor-Id") == nil)
        let body = try #require(request.httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        #expect(body["videoId"] as? String == "SkVqJ1SGeL0")
        #expect(body["contentCheckOk"] == nil && body["racyCheckOk"] == nil)
        let client = try #require((body["context"] as? [String: Any])?["client"] as? [String: Any])
        #expect(client["clientName"] as? String == "VISIONOS")
        #expect(client["visitorData"] == nil)
        #expect(Set(client.keys) == ["clientName", "clientVersion", "deviceMake", "deviceModel", "osName", "osVersion",
                                     "hl", "timeZone", "utcOffsetMinutes"])
    }
}
