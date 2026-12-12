import Foundation

/// A YouTube app identity that the player API is asked as.
///
/// Trice only uses clients that need no JavaScript player, no proof-of-origin token and no
/// sign-in. Their stream addresses are plain URLs, so Trice never runs YouTube's player code and
/// never deciphers anything. The values follow yt-dlp's client table
/// (`yt_dlp/extractor/youtube/_base.py`), which tracks what YouTube's own apps send; when YouTube
/// stops serving one of these clients, resolving fails with `extractionChanged` until they are
/// updated here.
struct InnerTubeClient: Sendable, Hashable {
    let name: String
    let version: String
    /// The `X-YouTube-Client-Name` number.
    let headerID: Int
    let userAgent: String
    let deviceMake: String
    let deviceModel: String
    let osName: String
    let osVersion: String

    /// YouTube's Apple Vision Pro app. Offers every resolution, but not "made for kids" videos.
    static let visionOS = InnerTubeClient(
        name: "VISIONOS", version: "1.02", headerID: 101,
        userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) "
            + "Version/26.0 Safari/605.1.15",
        deviceMake: "Apple", deviceModel: "RealityDevice17,1", osName: "visionOS", osVersion: "26.5.23O471")

    /// YouTube's iOS producer app. Offers only H.264 and AAC, but also "made for kids" videos.
    static let iOSProducer = InnerTubeClient(
        name: "IOS_PRODUCER", version: "0.147.945", headerID: 92,
        userAgent: "com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
        deviceMake: "Apple", deviceModel: "iPhone16,2", osName: "iPhone", osVersion: "18.3.2.22D82")

    /// In the order they are asked. The second is only asked when the first refuses a video without
    /// a reason that applies to every client.
    static let preferred: [InnerTubeClient] = [.visionOS, .iOSProducer]

    static func named(_ name: String) -> InnerTubeClient? { preferred.first { $0.name == name } }

    static let playerEndpoint = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!

    /// The player request. It carries no cookies, account or token, and does not pre-confirm
    /// content or age warnings: a video behind any of those is refused, not unlocked. With
    /// `visitorData`, the anonymous visitor ID YouTube issued earlier in this run, it sends that ID
    /// in `X-Goog-Visitor-Id`, as a browser does; it is not a sign-in and nothing is stored.
    func playerRequest(videoID: String, visitorData: String? = nil) -> URLRequest {
        var request = URLRequest(url: Self.playerEndpoint, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(String(headerID), forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(version, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        if let visitorData { request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        let body = PlayerRequestBody(
            context: .init(client: .init(clientName: name, clientVersion: version, deviceMake: deviceMake,
                                         deviceModel: deviceModel, osName: osName, osVersion: osVersion)),
            videoId: videoID)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        request.httpBody = try? encoder.encode(body)
        return request
    }

    private struct PlayerRequestBody: Encodable {
        struct Context: Encodable {
            struct Client: Encodable {
                let clientName: String
                let clientVersion: String
                let deviceMake: String
                let deviceModel: String
                let osName: String
                let osVersion: String
                var hl = "en"
                var timeZone = "UTC"
                var utcOffsetMinutes = 0
            }
            let client: Client
        }
        struct PlaybackContext: Encodable {
            struct Content: Encodable { var html5Preference = "HTML5_PREF_WANTS" }
            var contentPlaybackContext = Content()
        }
        let context: Context
        let videoId: String
        var playbackContext = PlaybackContext()
    }
}

/// What the player API said about a video that can be downloaded.
struct PlayerAnswer: Sendable {
    let videoID: String
    let title: String
    let author: String?
    let duration: Double
    let formats: [MediaFormat]
    /// The video's largest JPEG thumbnail on YouTube's image hosts, up to 1280 pixels wide.
    let thumbnail: URL?
    let client: InnerTubeClient
    /// YouTube serves the streams only once the length of any preroll ad has passed.
    let availableAt: Date
    let expiresAt: Date
}

enum PlayerVerdict: Sendable {
    case playable(PlayerAnswer)
    case refused(DownloadError)
    /// Refused without giving any reason, as the visionOS client is refused "made for kids"
    /// videos. Only this lets another client be asked.
    case clientRefused(DownloadError)
}

extension PlayerAnswer {
    /// Reads one player answer. Protected content is refused before anything else is looked at,
    /// and every gate (sign-in, age, members, region, content warning, bot check) is final.
    static func read(_ data: Data, videoID: String, client: InnerTubeClient, receivedAt: Date) -> PlayerVerdict {
        guard let json = try? JSONValue(data: data), json.object != nil else {
            return .refused(.extractionChanged(detail: "The player answer is not a JSON object."))
        }
        let playability = json["playabilityStatus"]
        let streaming = json["streamingData"]
        if isProtected(streaming) { return .refused(.drmProtected) }

        let reasons = reasonTexts(playability)
        let texts = reasons.map { $0.lowercased().replacingOccurrences(of: "\u{2019}", with: "'") }
        func says(_ phrases: String...) -> Bool { texts.contains { text in phrases.contains { text.contains($0) } } }
        let errorScreen = playability?["errorScreen"]
        if ["playerLegacyDesktopYpcOfferRenderer", "ypcTrailerRenderer", "playerLegacyDesktopYpcTrailerRenderer"]
            .contains(where: { errorScreen?[$0] != nil })
            || says("requires payment", "purchase", "rental", "premium") {
            return .refused(.drmProtected)
        }
        let status = playability?["status"]?.string?.uppercased()
        let ageGated = playability?["desktopLegacyAgeGateReason"] != nil
            || says("confirm your age", "age-restricted", "inappropriate")
        switch status {
        case "OK":
            // An answer that plays but marks the video as for adults only is still refused.
            if playability?["desktopLegacyAgeGateReason"] != nil
                || json["microformat"]?["playerMicroformatRenderer"]?["isFamilySafe"]?.bool == false {
                return .refused(.ageRestricted)
            }
        case "LOGIN_REQUIRED":
            if says("not a bot") || errorScreen?["playerCaptchaViewModel"] != nil { return .refused(.botCheck) }
            if says("private") { return .refused(.privateVideo) }
            if ageGated { return .refused(.ageRestricted) }
            if says("members-only", "join this channel") { return .refused(.membersOnly) }
            return .refused(.signInRequired)
        case "AGE_VERIFICATION_REQUIRED", "AGE_CHECK_REQUIRED":
            return .refused(.ageRestricted)
        case "CONTENT_CHECK_REQUIRED":
            return .refused(.contentWarning)
        case "LIVE_STREAM_OFFLINE":
            return .refused(.liveStream)
        case "UNPLAYABLE", "ERROR":
            if says("your country", "your region") { return .refused(.regionBlocked) }
            if says("private") { return .refused(.privateVideo) }
            if ageGated { return .refused(.ageRestricted) }
            if says("members-only", "join this channel") { return .refused(.membersOnly) }
            if says("not a bot") || errorScreen?["playerCaptchaViewModel"] != nil { return .refused(.botCheck) }
            if says("sign in", "signed in", "log in") { return .refused(.signInRequired) }
            if says("try again later") { return .refused(.rateLimited) }
            if says("live event", "premieres in", "premiere will begin") { return .refused(.liveStream) }
            // Any reason beyond "unavailable" is final; only a refusal that says nothing more may be
            // asked of another client.
            let bare = texts.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " .")) }
            guard bare.allSatisfy(refusalsWithoutReason.contains) else {
                return .refused(.unavailable(reason: reasons.first))
            }
            return .clientRefused(.unavailable(reason: reasons.first))
        default:
            return .refused(.extractionChanged(detail: "Unknown playability status \(status ?? "(none)")."))
        }

        let details = json["videoDetails"]
        guard details?["videoId"]?.string == videoID else {
            return .refused(.extractionChanged(detail: "The player answer is for another video."))
        }
        if details?["isLive"]?.bool == true || details?["isUpcoming"]?.bool == true
            || details?["isPostLiveDvr"]?.bool == true {
            return .refused(.liveStream)
        }
        guard let streaming else {
            return .refused(.extractionChanged(detail: "The player answer has no streaming data."))
        }
        let statedDuration = details?["lengthSeconds"]?.double ?? 0
        var formats: [MediaFormat] = []
        var withoutAddress = 0
        let entries = (streaming["formats"]?.array ?? []) + (streaming["adaptiveFormats"]?.array ?? [])
        for entry in entries {
            switch format(from: entry, videoDuration: statedDuration) {
            case let .some(.some(format)): formats.append(format)
            case .some(.none): withoutAddress += 1
            case .none: continue
            }
        }
        if formats.isEmpty {
            let detail = withoutAddress > 0 ? "Stream addresses are enciphered for the \(client.name) client."
                : streaming["serverAbrStreamingUrl"] != nil ? "Only SABR streaming is offered."
                : streaming["hlsManifestUrl"] != nil ? "Only an HLS playlist is offered."
                : "No stream is offered."
            return .refused(.extractionChanged(detail: detail))
        }
        let duration = statedDuration > 0 ? statedDuration : formats.compactMap(\.duration).max() ?? 0
        let title = details?["title"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? json["microformat"]?["playerMicroformatRenderer"]?["title"]?.text
        let expiresIn = streaming["expiresInSeconds"]?.double ?? 21_540
        return .playable(PlayerAnswer(
            videoID: videoID, title: title.flatMap { $0.isEmpty ? nil : $0 } ?? "YouTube video",
            author: details?["author"]?.string, duration: duration, formats: formats,
            thumbnail: thumbnail(in: details), client: client,
            availableAt: receivedAt.addingTimeInterval(prerollSeconds(json)),
            expiresAt: receivedAt.addingTimeInterval(expiresIn)))
    }

    /// What YouTube says when it refuses one client without a reason, lower-cased and without the
    /// final full stop.
    static let refusalsWithoutReason: Set<String> = [
        "video unavailable", "this video is unavailable", "this video isn't available", "this video is not available",
        "this video is unavailable on this device", "this video isn't available on this device",
        "the following content is not available on this app",
        "watch this content on the latest version of youtube",
    ]

    /// Thumbnails up to this width are taken. YouTube's largest, `maxresdefault.jpg`, is 1280 wide.
    static let maximumThumbnailWidth = 1280

    /// The thumbnail a download keeps as the item's artwork. Of the JPEGs on YouTube's image hosts
    /// in `videoDetails.thumbnail.thumbnails`, the widest up to `maximumThumbnailWidth` (as the
    /// answer states it), else the narrowest. Nil when there is none.
    static func thumbnail(in details: JSONValue?) -> URL? {
        let candidates = (details?["thumbnail"]?["thumbnails"]?.array ?? []).compactMap { entry -> (url: URL, width: Int)? in
            guard let address = entry["url"]?.string, let url = URL(string: address), isThumbnailAddress(url),
                  ["jpg", "jpeg"].contains(url.pathExtension.lowercased()) else { return nil }
            return (url, entry["width"]?.int ?? 0)
        }
        let fitting = candidates.filter { $0.width <= maximumThumbnailWidth }
        return (fitting.max { $0.width < $1.width } ?? candidates.min { $0.width < $1.width })?.url
    }

    /// Whether `url` is on YouTube's image hosts (`ytimg.com`, `ggpht.com`) and goes over HTTPS.
    /// Thumbnails are taken from nowhere else.
    static func isThumbnailAddress(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let host = url.host?.lowercased() else { return false }
        return ["ytimg.com", "ggpht.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// The anonymous visitor ID YouTube issues in an answer's `responseContext.visitorData`, as it
    /// does with its bot check for a request that had none. Only a plausible ID is taken: URL-safe
    /// base64 with percent escapes, of a reasonable length.
    static func visitorData(in data: Data) -> String? {
        guard let value = (try? JSONValue(data: data))?["responseContext"]?["visitorData"]?.string,
              (1...1024).contains(value.utf8.count),
              value.utf8.allSatisfy({ byte in
                  (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                      || [0x25, 0x2D, 0x2E, 0x3D, 0x5F].contains(byte)
              }) else { return nil }
        return value
    }

    /// Any sign of DRM anywhere in the streaming data: a license server, DRM parameters, a stream
    /// that names a DRM system, or any other field about DRM or licenses that is set, whatever its
    /// type. One protected stream is enough to refuse the whole video.
    static func isProtected(_ streaming: JSONValue?) -> Bool {
        guard let streaming else { return false }
        func isSet(_ value: JSONValue) -> Bool {
            switch value {
            case .null, .bool(false): false
            case let .string(text): !text.isEmpty
            case let .array(items): !items.isEmpty
            case let .object(members): !members.isEmpty
            default: true
            }
        }
        func scan(_ value: JSONValue) -> Bool {
            switch value {
            case let .object(members):
                members.contains { key, member in
                    let name = key.lowercased()
                    return ((name.contains("drm") || name.contains("license")) && isSet(member)) || scan(member)
                }
            case let .array(items):
                items.contains(where: scan)
            default:
                false
            }
        }
        return scan(streaming)
    }

    /// Everything YouTube says about why a video can't play, most specific first.
    static func reasonTexts(_ playability: JSONValue?) -> [String] {
        guard let playability else { return [] }
        let renderer = playability["errorScreen"]?["playerErrorMessageRenderer"]
        let interstitial = playability["errorScreen"]?["playerInterstitialRenderer"]?["content"]?["interstitialViewModel"]
        let candidates: [String?] = [
            playability["reason"]?.text, renderer?["reason"]?.text, renderer?["subreason"]?.text,
            interstitial?["title"]?["content"]?.string, interstitial?["description"]?["content"]?.string,
        ] + (playability["messages"]?.array ?? []).map(\.text)
        var seen = Set<String>()
        return candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// `nil` when the entry is not a stream Trice could use at all; `.some(nil)` when it is but has
    /// no plain address.
    private static func format(from entry: JSONValue, videoDuration: Double) -> MediaFormat?? {
        // Live and post-live adaptive streams, and streams delivered as an open-ended fragment
        // sequence, are not files that can be fetched by byte range.
        if entry["targetDurationSec"] != nil || entry["type"]?.string == "FORMAT_STREAM_TYPE_OTF" { return nil }
        // Dynamic-range-compressed duplicates of an audio stream.
        if entry["isDrc"]?.bool == true { return nil }
        guard let itag = entry["itag"]?.int, let mimeType = entry["mimeType"]?.string else { return nil }
        guard let address = entry["url"]?.string, let url = URL(string: address), url.scheme == "https" else {
            return .some(nil)
        }
        if isUpscaled(url) { return nil }
        let duration = entry["approxDurationMs"]?.double.map { $0 / 1000 }
        // A stream much shorter than the video was damaged when YouTube encoded it.
        if let duration, videoDuration > 0, duration < videoDuration / 2 { return nil }
        let (container, codecs) = MediaFormat.parseMimeType(mimeType)
        let videoCodec = codecs.lazy.compactMap(MediaFormat.videoCodec).first
        let audioCodec = codecs.lazy.compactMap(MediaFormat.audioCodec).first
        let kind: MediaFormat.Kind = container.hasPrefix("audio/") ? .audio
            : (videoCodec != nil && audioCodec != nil) ? .muxed : .video
        let transfer = entry["colorInfo"]?["transferCharacteristics"]?.string ?? ""
        let isHDR = transfer.hasSuffix("SMPTEST2084") || transfer.hasSuffix("ARIB_STD_B67")
            || (entry["qualityLabel"]?.string?.contains("HDR") ?? false)
        let track = entry["audioTrack"].flatMap { track -> MediaFormat.AudioTrack? in
            guard let id = track["id"]?.string else { return nil }
            return MediaFormat.AudioTrack(id: id, name: track["displayName"]?.string ?? id,
                                          isDefault: track["audioIsDefault"]?.bool ?? false)
        }
        let fps = entry["fps"]?.int
        return .some(MediaFormat(
            itag: itag, kind: kind, mimeType: container, codecs: codecs,
            videoCodec: kind == .audio ? nil : videoCodec, audioCodec: kind == .video ? nil : audioCodec,
            width: entry["width"]?.int, height: entry["height"]?.int,
            // Some streams state 1 fps; that means "unknown".
            fps: fps.flatMap { $0 > 1 ? $0 : nil },
            bitrate: entry["averageBitrate"]?.int ?? entry["bitrate"]?.int,
            contentLength: entry["contentLength"]?.int64.flatMap { $0 > 0 ? $0 : nil },
            duration: duration, isHDR: kind != .audio && isHDR, audioTrack: kind == .video ? nil : track, url: url,
            loudnessDb: kind == .video ? nil : entry["loudnessDb"]?.double.flatMap { $0.isFinite ? $0 : nil }))
    }

    /// Upscaled copies ("super resolution"), which YouTube marks with `sr=1` in the address's `xtags`.
    private static func isUpscaled(_ url: URL) -> Bool {
        let tags = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "xtags" }?.value ?? ""
        return tags.split(whereSeparator: { $0 == ":" || $0 == "&" || $0 == "," }).contains("sr=1")
    }

    /// Seconds of preroll ads before YouTube serves the streams: the skip time of a skippable ad,
    /// otherwise its length.
    static func prerollSeconds(_ json: JSONValue) -> TimeInterval {
        var renderers: [JSONValue] = []
        for placement in json["adPlacements"]?.array ?? [] {
            let renderer = placement["adPlacementRenderer"]
            guard renderer?["config"]?["adPlacementConfig"]?["kind"]?.string == "AD_PLACEMENT_KIND_START",
                  let ad = renderer?["renderer"]?["instreamVideoAdRenderer"] else { continue }
            renderers.append(ad)
        }
        for slot in json["adSlots"]?.array ?? [] {
            let renderer = slot["adSlotRenderer"]
            guard renderer?["adSlotMetadata"]?["triggerEvent"]?.string == "SLOT_TRIGGER_EVENT_BEFORE_CONTENT",
                  let content = renderer?["fulfillmentContent"]?["fulfilledLayout"]?["playerBytesAdLayoutRenderer"]?["renderingContent"]
            else { continue }
            if let ad = content["instreamVideoAdRenderer"] { renderers.append(ad) }
            for layout in content["playerBytesSequentialLayoutRenderer"]?["sequentialLayouts"]?.array ?? [] {
                if let ad = layout["playerBytesAdLayoutRenderer"]?["renderingContent"]?["instreamVideoAdRenderer"] {
                    renderers.append(ad)
                }
            }
        }
        return renderers.reduce(0) { total, ad in
            if let skip = ad["skipOffsetMilliseconds"]?.double { return total + skip / 1000 }
            let vars = ad["playerVars"]?.string ?? ""
            let length = URLComponents(string: "?" + vars)?.queryItems?.first { $0.name == "length_seconds" }?.value
            return total + (length.flatMap(Double.init) ?? 0)
        }.rounded(.up)
    }
}
