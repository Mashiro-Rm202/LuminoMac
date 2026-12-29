import Foundation
import CLibMPV

/// These fixtures never reach a real comment service.
private final class DanmakuFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let body: String
        if url.path == "/x/v2/dm/web/seg.so", url.query?.contains("oid=44&") == true {
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            var data = Data()
            let count = url.query?.hasSuffix("index=2") == true ? 1 : DanmakuService.segmentRowLimit + 1
            for _ in 0..<count { data.append(contentsOf: [10, 3, 58, 1, 65]) }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if url.path == "/x/v2/dm/web/seg.so", url.query?.contains("oid=33&") == true {
            let second = url.query?.hasSuffix("index=2") == true
            let row: [UInt8] = [10, 10, 8, second ? 2 : 1, 16, 232, 7, 24, 5, 58, 1, 65]
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(row + row))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        switch url.path {
        case "/x/web-interface/view":
            body = #"{"data":{"cid":1,"title":"test","pages":[{"cid":1,"page":1},{"cid":2,"page":2,"part":"second"}]}}"#
        case "/pgc/view/web/season":
            body = #"{"result":{"episodes":[{"id":1,"cid":1}]}}"#
        case "/1.xml":
            body = #"<i><d p="1,1,25,1">first</d></i>"#
        case "/2.xml":
            body = #"<i><d p="1,1,25,1">second</d></i>"#
        case "/barrage/base/dense":
            body = #"{"segment_index":{"0":{"segment_name":"0"}}}"#
        case "/barrage/segment/dense/0":
            let row = #"{"content":"a","time_offset":3}"#
            body = #"{"barrage_list":[null,42,"bad","# + String(repeating: row + ",", count: DanmakuService.segmentRowLimit) + row + "]}"
        case "/barrage/base/long":
            let pieces = (0...240).map { "\"\($0)\":{\"segment_start\":\($0 * 30000),\"segment_name\":\"\($0)\"}" }
            body = "{\"segment_index\":{" + pieces.joined(separator: ",") + "}}"
        case "/barrage/base/malformed":
            body = #"{"segment_index":{"0":{"segment_name":"0"},"1":{},"2":{"segment_name":"2"}}}"#
        case "/barrage/segment/malformed/0", "/barrage/segment/malformed/2":
            body = #"{"barrage_list":[{"content":"overlap","id":"same","time_offset":3}]}"#
        case "/Shows/slowshow/Episodes":
            let response = HTTPURLResponse(url: url, statusCode: 504, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data())
            client?.urlProtocolDidFinishLoading(self)
            return
        case "/Shows/unauthshow/Episodes":
            let response = HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data())
            client?.urlProtocolDidFinishLoading(self)
            return
        case "/Users/u/Items/ep-slow":
            body = #"{"Id":"ep-slow","Name":"Slow Ep","Type":"Episode","SeriesId":"slowshow","SeasonId":"season-slow","IndexNumber":2}"#
        case "/Users/u/Items/ep-unauth":
            preconditionFailure("unauthorized primary episode request must not retry fetchItemDetail")
        case "/Users/u/Items":
            if url.query?.contains("ParentId=season-slow") == true {
                body = #"{"Items":[{"Id":"ep-slow-1","Name":"Ep 1","Type":"Episode","SeriesId":"slowshow","SeasonId":"season-slow","IndexNumber":1},{"Id":"ep-slow","Name":"Slow Ep","Type":"Episode","SeriesId":"slowshow","SeasonId":"season-slow","IndexNumber":2}]}"#
            } else {
                body = #"{"Items":[]}"#
            }
        default:
            guard url.path.hasPrefix("/barrage/segment/long/"), let n = Int(url.lastPathComponent) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let rows = (0..<40).map { "{\"content\":\"same\",\"id\":\"\(n)-\($0)\",\"time_offset\":\(n * 30000 + $0)}" }
            body = "{\"barrage_list\":[" + rows.joined(separator: ",") + "]}"
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

enum DanmakuRegression {
    @MainActor static func run() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DanmakuFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let service = DanmakuService(session: session)
        var settings = DanmakuSettings()
        settings.onlineMatching = true
        func candidate(_ id: String, title: String = "Test") -> DanmakuCandidate {
            DanmakuCandidate(id: id, platform: "qq", platformLabel: "腾讯", title: title, subtitle: "",
                             episodeTitle: nil, episodeNumber: 3, targetId: id, extraId: nil)
        }

        let bili = DanmakuCandidate(id: "b", platform: "bilibili", platformLabel: "B", title: "", subtitle: "",
                                    episodeTitle: nil, episodeNumber: 1, targetId: "33", extraId: nil, commentDuration: 720)
        let segmented = try await service.fetchComments(for: bili, settings: settings)
        precondition(segmented.comments.count == 2 && segmented.loadedSegments == 2 && !segmented.isPartial)
        precondition(segmented.comments.allSatisfy { $0.time == 1 && $0.text == "A" && $0.mode == .top })
        for invalid in [Data([10, 127]), Data(repeating: 255, count: 11), Data([0])] {
            precondition((try? BiliSegment.decode(invalid, index: 1)) == nil)
        }
        print("PASS Bilibili segment decoding, repeat IDs, malformed lengths and varints")
        let heavy = DanmakuCandidate(id: "b", platform: "bilibili", platformLabel: "B", title: "", subtitle: "",
                                     episodeTitle: nil, episodeNumber: 1, targetId: "44", extraId: nil, commentDuration: 720)
        let dense = try await service.fetchComments(for: heavy, settings: settings)
        precondition(dense.comments.count == DanmakuService.segmentRowLimit + 1 && dense.loadedSegments == 2)
        precondition(dense.isPartial && dense.budgetReached && dense.coverageText.contains("上限"))
        let qq = try await service.fetchComments(for: candidate("dense"), settings: settings)
        precondition(qq.comments.count == DanmakuService.segmentRowLimit && qq.isPartial && qq.budgetReached)
        let huge = #"<i><d p="1,1,25,1">"# + String(repeating: "字", count: 100_000) + #"</d><d p="2,1,25,1">后</d></i>"#
        let clipped = try service.parseBilibiliXML(data: Data(huge.utf8), source: "local")
        precondition(clipped.isPartial && clipped.comments.count == 2 && clipped.comments.last?.text == "后")
        precondition(clipped.comments.first?.text == String(repeating: "字", count: 8192 / 3))
        print("PASS segmented truncation, later segments and UTF-8 safe XML clipping")
        let long = candidate("long")
        var firstBatch: DanmakuService.CommentResult?
        let full = try await service.fetchComments(for: long, settings: settings, position: 7200) {
            if firstBatch == nil { firstBatch = $0 }
        }
        guard let preview = firstBatch else { preconditionFailure("missing near-playback preview") }
        precondition(preview.isPartial && preview.pendingSegments > 0 && preview.totalSegments == 241)
        precondition(preview.comments.first!.time > 6000)
        precondition(full.comments.count == 9640 && full.loadedSegments == 241 && !full.isPartial)
        precondition(full.comments.first!.time == 0 && full.comments.last!.time > 7200)
        let malformed = try await service.fetchComments(for: candidate("malformed"), settings: settings)
        precondition(malformed.comments.count == 1 && malformed.totalSegments == 3 && malformed.loadedSegments == 2)
        precondition(malformed.missingSegments == 1 && malformed.pendingSegments == 0 && malformed.isPartial)

        let interrupted = Task {
            try await service.fetchComments(for: long, settings: settings, position: 200) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            _ = try await interrupted.value
            preconditionFailure("cancelled request published its final result")
        } catch is CancellationError {}

        let prefix = "<i><maxlimit>9600</maxlimit>" + String(repeating: #"<d p="1,1,25,1">x</d>"#, count: 12000)
        let valid = try service.parseBilibiliXML(data: Data((prefix + "</i>").utf8), source: "local")
        let truncated = try service.parseBilibiliXML(data: Data(prefix.utf8), source: "local")
        precondition(valid.comments.count == 12000 && !valid.isPartial)
        precondition(truncated.comments.count == 12000 && truncated.isPartial)
        let page = try await service.resolveBilibiliURL("https://www.bilibili.com/video/BVabc?p=2")
        precondition(page.comments.first?.text == "second" && !page.isPartial)
        for link in ["https://www.bilibili.com/video/BVabc?p=3", "https://www.bilibili.com/bangumi/play/ep2"] {
            do {
                _ = try await service.resolveBilibiliURL(link)
                preconditionFailure("wrong page or episode silently mapped to first")
            } catch {
                precondition((error as NSError).domain == "DanmakuService")
            }
        }
        let first = candidate("season1", title: "Test 第一季")
        let second = candidate("season2", title: "Test 第二季")
        let conflict = DanmakuSearchResult(candidates: [first, long], warnings: [])
        precondition(conflict.autoCandidate(season: 2, episode: 3) == nil)
        let both = DanmakuSearchResult(candidates: [first, second], warnings: [])
        precondition(both.autoCandidate(season: 2, episode: 3) == second)
        precondition(both.autoCandidate(season: nil, episode: 3) == nil)

        let broad = DanmakuSearchResult(candidates: [candidate("other", title: "Another show"), long],
                                        warnings: [], query: "Test")
        precondition(broad.autoCandidate(season: 1, episode: 3) == long)

        var clock = DanmakuSmoothClock()
        clock.sync(mediaTime: 10, isPlaying: true, isBuffering: false, speed: 1, wallTime: 100)
        var previous = 10.0
        for frame in 1...240 {
            let current = clock.sample(at: 100 + Double(frame) / 60)
            precondition(current >= previous)
            if frame >= 60 { precondition(current == previous) }
            previous = current
        }
        precondition(clock.isStale(at: 104))
        clock.sync(mediaTime: 10.1, isPlaying: true, isBuffering: false, speed: 1, wallTime: 104)
        precondition(!clock.isStale(at: 104) && clock.sample(at: 104.01) >= previous)
        clock.sync(mediaTime: 10.1, isPlaying: true, isBuffering: true, speed: 1, wallTime: 104.1)
        let frozen = clock.sample(at: 104.2)
        precondition(frozen >= previous && clock.sample(at: 109) == frozen)
        clock.sync(mediaTime: 3, isPlaying: false, isBuffering: false, speed: 1, wallTime: 110, timelineID: 1)
        precondition(clock.sample(at: 111) == 3)
        clock.sync(mediaTime: 3, isPlaying: true, isBuffering: false, speed: 1, wallTime: 112, timelineID: 1)
        precondition(clock.sample(at: 112.2) > 3)

        let item = full.comments[0]
        let prepared = PreparedDanmaku(items: [PreparedItem(comment: item, unitLength: 4, lane: 0)])
        precondition(prepared.hasActiveWindow(at: 0, settings: settings))
        settings.allowScroll = false
        precondition(!prepared.hasActiveWindow(at: 0, settings: settings))
        let cache = DanmakuSpriteCache()
        precondition(cache.sprite(for: item) == nil)
        await withCheckedContinuation { continuation in
            cache.renderPending(fontName: "", fontSize: 22, weight: .semibold, scale: 2) {
                continuation.resume()
            }
        }
        guard let sprite = cache.sprite(for: item) else { preconditionFailure("failed to render text") }
        precondition(cache.sprite(for: full.comments[1]) === sprite)
        precondition(sprite.image.width > 1 && sprite.image.height > 1)
        guard let pixels = sprite.image.dataProvider?.data, let bytes = CFDataGetBytePtr(pixels) else {
            preconditionFailure("sprite pixels not available")
        }
        let rgba = UnsafeBufferPointer(start: bytes, count: CFDataGetLength(pixels))
        precondition(rgba.contains(255), "empty glyph bitmap")
        cache.clear()
        precondition(cache.sprite(for: item) == nil)
        cache.renderPending(fontName: "", fontSize: 22, weight: .semibold, scale: 2) {
            preconditionFailure("cancelled sprite task published a stale result")
        }
        cache.clear()
        print("PASS 241 segments / 9640 comments, partial XML, season and page selection, clock stall and sprite reuse")

        // Round 15 regression checks:
        // 1. Seek verification decision model (playing/paused off-target landings, rapid jumps, stall/seeking, EOF)
        precondition(MPVController.evaluateSeekVerificationStep(
            target: 120, currentPosition: 119, previousPosition: 119,
            isSeeking: false, isPaused: true, isPausedForCache: false, isAtEOF: false, attempts: 1, stableTicks: 0
        ) == .commitNow)
        // Paused at 115s and 125s for target 120s: settles cleanly in 2 ticks (~240ms)
        for landed in [115.0, 125.0] {
            let s1 = MPVController.evaluateSeekVerificationStep(
                target: 120, currentPosition: landed, previousPosition: landed,
                isSeeking: false, isPaused: true, isPausedForCache: false, isAtEOF: false, attempts: 1, stableTicks: 0
            )
            precondition(s1 == .keepWaiting(nextStableTicks: 1, nextPosition: landed))
            let s2 = MPVController.evaluateSeekVerificationStep(
                target: 120, currentPosition: landed, previousPosition: landed,
                isSeeking: false, isPaused: true, isPausedForCache: false, isAtEOF: false, attempts: 2, stableTicks: 1
            )
            precondition(s2 == .commitNow)
        }
        // Playing at 115s and 125s: advancing across 2 ticks commits real position
        for landed in [115.0, 125.0] {
            let s1 = MPVController.evaluateSeekVerificationStep(
                target: 120, currentPosition: landed + 0.12, previousPosition: landed,
                isSeeking: false, isPaused: false, isPausedForCache: false, isAtEOF: false, attempts: 1, stableTicks: 0
            )
            precondition(s1 == .keepWaiting(nextStableTicks: 1, nextPosition: landed + 0.12))
            let s2 = MPVController.evaluateSeekVerificationStep(
                target: 120, currentPosition: landed + 0.24, previousPosition: landed + 0.12,
                isSeeking: false, isPaused: false, isPausedForCache: false, isAtEOF: false, attempts: 2, stableTicks: 1
            )
            precondition(s2 == .commitNow)
        }
        // Late jump resets stability; active seeking or cache stall never commits prematurely
        precondition(MPVController.evaluateSeekVerificationStep(
            target: 120, currentPosition: 125, previousPosition: 80,
            isSeeking: false, isPaused: true, isPausedForCache: false, isAtEOF: false, attempts: 2, stableTicks: 1
        ) == .keepWaiting(nextStableTicks: 0, nextPosition: 125))
        precondition(MPVController.evaluateSeekVerificationStep(
            target: 120, currentPosition: 115, previousPosition: 115,
            isSeeking: true, isPaused: false, isPausedForCache: false, isAtEOF: false, attempts: 15, stableTicks: 0
        ) == .giveUp)
        precondition(MPVController.evaluateSeekVerificationStep(
            target: 120, currentPosition: 115, previousPosition: 115,
            isSeeking: false, isPaused: false, isPausedForCache: true, isAtEOF: false, attempts: 5, stableTicks: 0
        ) == .keepWaiting(nextStableTicks: 0, nextPosition: 115))
        precondition(MPVController.evaluateSeekVerificationStep(
            target: 120, currentPosition: 110, previousPosition: 110,
            isSeeking: false, isPaused: true, isPausedForCache: false, isAtEOF: true, attempts: 1, stableTicks: 0
        ) == .commitNow)

        // 2. Same-origin static seed matchKey & resume-aware preview budget
        let origin = URL(string: "https://media.example.com")!
        let uPreview = URL(string: "https://media.example.com/Videos/e5/stream.mkv?MediaSourceId=s1&Static=true&PlaySessionId=aaa&api_key=tok1")!
        let uFormal = URL(string: "https://media.example.com/Videos/e5/stream.mkv?MediaSourceId=s1&Static=true&PlaySessionId=bbb&api_key=tok1")!
        let uOtherSource = URL(string: "https://media.example.com/Videos/e5/stream.mkv?MediaSourceId=s2&Static=true&PlaySessionId=bbb&api_key=tok1")!
        let uOtherAccount = URL(string: "https://media.example.com/Videos/e5/stream.mkv?MediaSourceId=s1&Static=true&PlaySessionId=bbb&api_key=tok2")!
        let uDupQuery1 = URL(string: "https://media.example.com/Videos/e5/stream.mkv?MediaSourceId=s1&tag=a&tag=b&PlaySessionId=1&api_key=tok1")!
        let uDupQuery2 = URL(string: "https://media.example.com/Videos/e5/stream.mkv?MediaSourceId=s1&tag=a&PlaySessionId=2&api_key=tok1")!
        let uExternal = URL(string: "https://cdn.example.net/file.mkv?sig=1&PlaySessionId=aaa")!
        let k1 = RangeStream.sameOriginStaticMatchKey(for: uPreview, serverOrigin: origin, itemId: "e5", mediaSourceId: "s1", isTranscoding: false)
        let k2 = RangeStream.sameOriginStaticMatchKey(for: uFormal, serverOrigin: origin, itemId: "e5", mediaSourceId: "s1", isTranscoding: false)
        let kOtherSrc = RangeStream.sameOriginStaticMatchKey(for: uOtherSource, serverOrigin: origin, itemId: "e5", mediaSourceId: "s2", isTranscoding: false)
        let kOtherAcc = RangeStream.sameOriginStaticMatchKey(for: uOtherAccount, serverOrigin: origin, itemId: "e5", mediaSourceId: "s1", isTranscoding: false)
        let kDup1 = RangeStream.sameOriginStaticMatchKey(for: uDupQuery1, serverOrigin: origin, itemId: "e5", mediaSourceId: "s1", isTranscoding: false)
        let kDup2 = RangeStream.sameOriginStaticMatchKey(for: uDupQuery2, serverOrigin: origin, itemId: "e5", mediaSourceId: "s1", isTranscoding: false)
        precondition(k1 != nil && k1 == k2)
        func key(_ extra: String) -> String? {
            let u = URL(string: uPreview.absoluteString + extra)!
            return RangeStream.sameOriginStaticMatchKey(for: u, serverOrigin: origin, itemId: "e5", mediaSourceId: "s1", isTranscoding: false)
        }
        precondition(key("&tag=a&tag=b") != key("&tag=b&tag=a"))
        precondition(key("&flag") != key("&flag="))
        precondition(key("&tag=X") != key("&Tag=X"))
        precondition(key("&PlaySessionId=other") != k1)
        precondition(kOtherSrc != k1 && kOtherAcc != k1 && kDup1 != kDup2)
        func signedKey(_ url: URL) -> String? {
            RangeStream.previewMatchKey(for: url, serverOrigin: origin, itemId: "e5",
                                        mediaSourceId: "s1", isTranscoding: false)
        }
        precondition(signedKey(uExternal) != nil)
        precondition(signedKey(uExternal) != signedKey(uExternal.appending(queryItems: [URLQueryItem(name: "PlaySessionId", value: "2")])))
        precondition(RangeStream.sameOriginStaticMatchKey(for: uExternal, serverOrigin: origin, itemId: "e5", mediaSourceId: "s1", isTranscoding: false) == nil)
        precondition(RangeStream.sameOriginStaticMatchKey(for: uPreview, serverOrigin: origin, itemId: "e5", mediaSourceId: "s1", isTranscoding: true) == nil)
        precondition(RangeStream.Preview.byteBudget(bitrate: 20_000_000, size: nil, duration: 1800, startPosition: 600) == RangeStream.firstPage)
        precondition(RangeStream.Preview.byteBudget(bitrate: 20_000_000, size: nil, duration: 1800, startPosition: 0) == 25_000_000)

        // 3. EmbyResumePolicy in-session confirmed priority & cross-device preservation
        let serverA = UUID()
        let serverB = UUID()
        precondition(EmbyResumePolicy.sessionKey(serverId: serverA, itemId: "e5") != EmbyResumePolicy.sessionKey(serverId: serverB, itemId: "e5"))
        func makeResumeItem(posSeconds: Double, played: Bool = false, durSeconds: Double = 1800, mediaSources: [EmbyMediaSource] = []) -> EmbyMediaItem {
            EmbyMediaItem(
                id: "e5", serverId: serverA, name: "Ep 5", originalTitle: nil, type: "Episode",
                overview: nil, productionYear: nil, premiereDate: nil, dateCreated: nil,
                communityRating: nil, officialRating: nil,
                runTimeTicks: Int64(durSeconds * 10_000_000), genres: [], studios: [], people: [],
                seriesId: "s", seriesName: "Show", seasonId: "sea", seasonName: "S1",
                parentIndexNumber: 1, indexNumber: 5,
                playbackPositionTicks: Int64(posSeconds * 10_000_000),
                isPlayed: played, isFavorite: false, primaryImageTag: nil, backdropImageTag: nil,
                parentBackdropItemId: nil, parentBackdropImageTag: nil, mediaSources: mediaSources, localFilePath: nil
            )
        }
        let ep5OldServer = makeResumeItem(posSeconds: 120) // 2 min on server
        let localStale = WatchHistoryEntry(
            id: "emby:\(serverA.uuidString):e5", title: "Ep 5", subtitle: "A", itemType: "Episode",
            serverId: serverA, embyItemId: "e5", seriesId: "s", seasonNumber: 1, episodeNumber: 5,
            localFilePath: nil, posterURL: nil, backdropURL: nil,
            positionSeconds: 900, durationSeconds: 1800, lastWatchedAt: Date()
        )
        // Explicit start always wins
        precondition(EmbyResumePolicy.effectiveStartPosition(explicitStart: 0, sessionConfirmedPosition: 900, item: ep5OldServer, localHistoryEntry: localStale) == 0)
        // In-session confirmed 15 min overrides stale 2 min snapshot
        precondition(EmbyResumePolicy.effectiveStartPosition(explicitStart: nil, sessionConfirmedPosition: 900, item: ep5OldServer, localHistoryEntry: localStale) == 900)
        // In-session completed / restarted at 0 overrides stale 2 min snapshot
        precondition(EmbyResumePolicy.effectiveStartPosition(explicitStart: nil, sessionConfirmedPosition: 0, item: ep5OldServer, localHistoryEntry: localStale) == 0)
        precondition(EmbyResumePolicy.effectiveStartPosition(explicitStart: nil, sessionConfirmedPosition: 1790, item: ep5OldServer, localHistoryEntry: localStale) == 0)
        // Fresh launch preserves newer cross-device server position over older local history
        let ep5CrossDevice = makeResumeItem(posSeconds: 1500)
        precondition(EmbyResumePolicy.effectiveStartPosition(explicitStart: nil, sessionConfirmedPosition: nil, item: ep5CrossDevice, localHistoryEntry: localStale) == 1500)
        // Server 0 falls back to non-completed local history
        let ep5ServerZero = makeResumeItem(posSeconds: 0)
        precondition(EmbyResumePolicy.effectiveStartPosition(explicitStart: nil, sessionConfirmedPosition: nil, item: ep5ServerZero, localHistoryEntry: localStale) == 900)

        let completedElsewhere = makeResumeItem(posSeconds: 0, played: true)
        precondition(EmbyResumePolicy.effectiveStartPosition(item: completedElsewhere, localHistoryEntry: localStale) == 0)
        precondition(EmbyResumePolicy.effectiveStartPosition(sessionConfirmedPosition: 80, item: completedElsewhere, localHistoryEntry: localStale) == 80)
        precondition(EmbyResumePolicy.effectiveStartPosition(item: makeResumeItem(posSeconds: 90, played: true), localHistoryEntry: localStale) == 90)
        var hidden = DanmakuSmoothClock()
        hidden.sync(mediaTime: 2, isPlaying: true, isBuffering: false, speed: 1, wallTime: 100)
        hidden.sync(mediaTime: 202, isPlaying: false, isBuffering: false, speed: 1, wallTime: 300)
        hidden.realignWhenHidden(at: 301)
        precondition(hidden.sample(at: 302) == 202)

        // 4. Subtitle extension inference & stable tie-breaking
        precondition(EmbyClient.subtitleFileExtension(deliveryURL: URL(string: "https://media.test/Subtitles/1/Stream.vtt")!, codec: "subrip") == "vtt")
        precondition(EmbyClient.subtitleFileExtension(deliveryURL: URL(string: "https://media.test/sub?fmt=ass")!, codec: "srt") == "ass")
        precondition(EmbyClient.subtitleFileExtension(deliveryURL: URL(string: "https://media.test/sub")!, codec: "subrip") == "srt")
        precondition(EmbyClient.subtitleFileExtension(deliveryURL: URL(string: "https://media.test/sub")!, codec: "pgssub") == "sup")
        let embZh = MPVTrack(id: 1, type: "sub", title: "简体", lang: "chs", codec: "ass", isSelected: false, isDefault: false, isExternal: false)
        let extZh1 = MPVTrack(id: -2, type: "sub", title: "简体外挂1", lang: "chs", codec: "srt", isSelected: false, isDefault: false, isExternal: true)
        let extZh2 = MPVTrack(id: -3, type: "sub", title: "简体外挂2", lang: "chs", codec: "srt", isSelected: false, isDefault: false, isExternal: true)
        // External Chinese text subtitle beats non-default embedded Chinese thanks to +8 text + +4 external;
        // Equal-score externals pick the FIRST (-2), never the LAST (-3).
        precondition(MPVController.pickBestSubtitle(from: [embZh, extZh1, extZh2], preference: .simplifiedChinese)?.track.id == -2)
        // .firstAvailable still respects isDefault or first track
        let embDefault = MPVTrack(id: 2, type: "sub", title: "Eng", lang: "en", codec: "srt", isSelected: false, isDefault: true, isExternal: false)
        precondition(MPVController.pickBestSubtitle(from: [embZh, embDefault, extZh1], preference: .firstAvailable)?.track.id == 2)

        // 5. Resolved bitrate & slow-monitor threshold curve
        let highSrc = EmbyMediaSource(id: "src-4k", name: "4K", container: "mkv", size: nil, bitrate: 60_000_000, directStreamUrl: nil, transcodingUrl: nil, supportsDirectPlay: true, supportsDirectStream: true, supportsTranscoding: false, mediaStreams: [])
        let lowSrc = EmbyMediaSource(id: "src-low", name: "Low", container: "mkv", size: nil, bitrate: 4_000_000, directStreamUrl: nil, transcodingUrl: nil, supportsDirectPlay: true, supportsDirectStream: true, supportsTranscoding: false, mediaStreams: [])
        let zeroSrc = EmbyMediaSource(id: "src-zero", name: "Zero", container: "mkv", size: nil, bitrate: 0, directStreamUrl: nil, transcodingUrl: nil, supportsDirectPlay: true, supportsDirectStream: true, supportsTranscoding: false, mediaStreams: [])
        let lightEp = makeResumeItem(posSeconds: 0)
        let highRes = EmbyPlaybackResolution(streamURL: uPreview, headers: [:], allowInsecureTLS: false, mediaSourceId: "src-4k", selectedSource: highSrc, isTranscoding: false, externalSubtitles: [])
        let zeroRes = EmbyPlaybackResolution(streamURL: uPreview, headers: [:], allowInsecureTLS: false, mediaSourceId: "src-zero", selectedSource: zeroSrc, isTranscoding: false, externalSubtitles: [])
        precondition(EmbyClient.resolvedBitrate(resolution: highRes, item: lightEp) == 60_000_000)
        // Must not borrow an unrelated version's bitrate when resolved source has 0/missing bitrate
        let multiEp = makeResumeItem(posSeconds: 0, mediaSources: [lowSrc])
        precondition(EmbyClient.resolvedBitrate(resolution: zeroRes, item: multiEp) == nil)
        precondition(PlayerView.embySlowThresholdKBps(for: nil) == 1200.0)
        precondition(PlayerView.embySlowThresholdKBps(for: 0) == 1200.0)
        precondition(PlayerView.embySlowThresholdKBps(for: 4_000_000) == 600.0)
        precondition(PlayerView.embySlowThresholdKBps(for: 80_000_000) == 2500.0)

        // 6. EmbyClient series-only missing SeasonId fallback + 401 immediate propagation
        let mockClient = EmbyClient(session: session, deviceId: "mock")
        let mockServer = EmbyServer(name: "mock", baseURL: "https://media.test", username: "u", accessToken: "tok", userId: "u")
        let slowEpItem = EmbyMediaItem(
            id: "ep-slow", serverId: mockServer.id, name: "Slow Ep", originalTitle: nil, type: "Episode",
            overview: nil, productionYear: nil, premiereDate: nil, dateCreated: nil,
            communityRating: nil, officialRating: nil, runTimeTicks: nil, genres: [], studios: [], people: [],
            seriesId: "slowshow", seriesName: "Slow Show", seasonId: nil, seasonName: nil,
            parentIndexNumber: 1, indexNumber: 2, playbackPositionTicks: 0, isPlayed: false, isFavorite: false,
            primaryImageTag: nil, backdropImageTag: nil, parentBackdropItemId: nil, parentBackdropImageTag: nil,
            mediaSources: [], localFilePath: nil
        )
        let recovered = try await mockClient.playbackEpisodes(server: mockServer, item: slowEpItem)
        precondition(recovered.map(\.id) == ["ep-slow-1", "ep-slow"])
        let unauthEpItem = EmbyMediaItem(
            id: "ep-unauth", serverId: mockServer.id, name: "Unauth Ep", originalTitle: nil, type: "Episode",
            overview: nil, productionYear: nil, premiereDate: nil, dateCreated: nil,
            communityRating: nil, officialRating: nil, runTimeTicks: nil, genres: [], studios: [], people: [],
            seriesId: "unauthshow", seriesName: "Unauth Show", seasonId: nil, seasonName: nil,
            parentIndexNumber: 1, indexNumber: 1, playbackPositionTicks: 0, isPlayed: false, isFavorite: false,
            primaryImageTag: nil, backdropImageTag: nil, parentBackdropItemId: nil, parentBackdropImageTag: nil,
            mediaSources: [], localFilePath: nil
        )
        do {
            _ = try await mockClient.playbackEpisodes(server: mockServer, item: unauthEpItem)
            preconditionFailure("401 unauthorized should propagate immediately")
        } catch EmbyClientError.unauthorized {}

        // 7. RangeStreamRegistry replacement & deinit cancel without leaking URLSession delegate cycle
        do {
            if let handle = mpv_create() {
                mpv_set_option_string(handle, "vo", "null")
                mpv_set_option_string(handle, "ao", "null")
                if mpv_initialize(handle) >= 0 {
                    var reg: RangeStreamRegistry? = RangeStreamRegistry()
                    reg?.register(handle)
                    let uri1 = reg?.prepare(url: uPreview, allowSelfSigned: false) { _ in }
                    let uri2 = reg?.prepare(url: uFormal, allowSelfSigned: false) { _ in }
                    precondition(uri1 != nil && uri2 != nil && uri1 != uri2)
                    reg = nil // triggers deinit -> reset() -> cancels unclaimed uri2 reader
                }
                mpv_terminate_destroy(handle)
            }
        }

        // 8. Danmaku filter-all-empty semantics
        let allBlocked = DanmakuOverlayView.runFilterStage(
            comments: [DanmakuComment(id: "1", time: 1, mode: .scroll, colorHex: 0xFFFFFF, text: "spam", source: "t")],
            keywords: ["spam"],
            regexPatterns: []
        )
        precondition(allBlocked.isEmpty)

        // 9. Non-linear playback speed slider scale & fixed-width label invariants
        precondition(PlaybackSpeedScale.fraction(for: 0.25) == 0.0)
        precondition(abs(PlaybackSpeedScale.fraction(for: 2.0) - 0.80) < 1e-9)
        precondition(PlaybackSpeedScale.fraction(for: 4.0) == 1.0)
        var prevFrac = -1.0
        for step in 5...40 { // 0.25 ... 2.00 in 0.05 increments
            let speed = Double(step) * 0.05
            let frac = PlaybackSpeedScale.fraction(for: speed)
            precondition(frac > prevFrac, "fraction must be strictly increasing")
            prevFrac = frac
            precondition(abs(PlaybackSpeedScale.speed(fromFraction: frac) - speed) < 1e-9, "round-trip failed at \(speed)")
            precondition(PlaybackSpeedScale.fixedLabel(speed).count == 5, "fixedLabel must stay 5 chars at \(speed)")
        }
        for step in 21...40 { // 2.10 ... 4.00 in 0.10 increments
            let speed = Double(step) * 0.10
            let frac = PlaybackSpeedScale.fraction(for: speed)
            precondition(frac > prevFrac)
            prevFrac = frac
            precondition(abs(PlaybackSpeedScale.speed(fromFraction: frac) - speed) < 1e-9, "round-trip failed at \(speed)")
            precondition(PlaybackSpeedScale.fixedLabel(speed).count == 5)
        }
        precondition(PlaybackSpeedScale.fixedLabel(1.0) == "1.00×")
        precondition(PlaybackSpeedScale.fixedLabel(1.05) == "1.05×")
        precondition(PlaybackSpeedScale.fixedLabel(1.5) == "1.50×")
        precondition(PlaybackSpeedScale.presetLabel(1.0) == "1×")
        precondition(PlaybackSpeedScale.presetLabel(1.25) == "1.25×")
        precondition(PlaybackSpeedScale.stepped(from: 1.0, delta: 0.05) == 1.05)
        precondition(PlaybackSpeedScale.stepped(from: 1.05, delta: -0.05) == 1.0)
        precondition(PlaybackSpeedScale.stepped(from: 0.25, delta: -0.05) == 0.25)
        precondition(PlaybackSpeedScale.stepped(from: 4.0, delta: 0.05) == 4.0)
        precondition(PlaybackSpeedScale.stepped(from: 1.23, delta: 0.05) == 1.30)
        precondition(PlaybackSpeedScale.stepped(from: 1.23, delta: -0.05) == 1.20)

        // 10. DanmakuSmoothClock speed-change, high-speed delivery lag, and post-seek A/V settle (zero teleport / zero freeze)
        do {
            // 10a. Speed ramp 1.0x -> 2.5x with stale mediaTime on speed-only updates must never freeze or jump
            var c = DanmakuSmoothClock()
            var wall = 200.0
            var realMedia = 20.0
            var spd = 1.0
            var lastPubWall = wall
            var lastPubMedia = realMedia
            let frameDt = 1.0 / 60.0
            c.sync(mediaTime: realMedia, isPlaying: true, isBuffering: false, speed: spd, wallTime: wall, mediaWallTime: wall, timelineID: 1)
            var lastDisp = c.sample(at: wall + frameDt)
            for frame in 1...180 {
                wall += frameDt
                realMedia += frameDt * spd
                if frame >= 20 && frame <= 80 && frame % 4 == 0 {
                    spd += 0.1
                    // Speed-only update with stale lastPubMedia
                    c.sync(mediaTime: lastPubMedia, isPlaying: true, isBuffering: false, speed: spd, wallTime: wall, timelineID: 1)
                }
                if wall - lastPubWall >= 0.12 {
                    lastPubWall = wall
                    let captureWall = wall - 0.020
                    lastPubMedia = realMedia - 0.020 * spd
                    c.sync(mediaTime: lastPubMedia, isPlaying: true, isBuffering: false, speed: spd, wallTime: wall, mediaWallTime: captureWall, timelineID: 1)
                }
                let disp = c.sample(at: wall + frameDt)
                let delta = disp - lastDisp
                let expected = frameDt * spd
                precondition(delta >= expected * 0.25, "danmaku froze during speed ramp at frame \(frame): delta=\(delta)")
                precondition(delta <= max(0.05, expected * 1.6), "danmaku jumped during speed ramp at frame \(frame): delta=\(delta)")
                lastDisp = disp
            }

            // 10b. Speed switch 3.0x -> 1.0x with +0.55s libmpv audio-flush jump must glide smoothly without teleporting
            var c2 = DanmakuSmoothClock()
            var w2 = 300.0
            c2.sync(mediaTime: 50.0, isPlaying: true, isBuffering: false, speed: 1.0, wallTime: w2, mediaWallTime: w2, timelineID: 2)
            var prev2 = c2.sample(at: w2)
            w2 += frameDt
            var m2 = 50.56
            var lastSync2 = w2
            // Audio flush jumps mediaTime ahead by +0.55s on same timelineID
            c2.sync(mediaTime: m2, isPlaying: true, isBuffering: false, speed: 1.0, wallTime: w2, mediaWallTime: w2, timelineID: 2)
            for _ in 1...120 {
                let d = c2.sample(at: w2)
                precondition(d >= prev2)
                precondition(d - prev2 <= frameDt * 1.50, "danmaku teleported on +0.55s settle: \(d - prev2)")
                prev2 = d
                w2 += frameDt
                m2 += frameDt
                if w2 - lastSync2 >= 0.18 {
                    lastSync2 = w2
                    c2.sync(mediaTime: m2, isPlaying: true, isBuffering: false, speed: 1.0, wallTime: w2, mediaWallTime: w2, timelineID: 2)
                }
            }
            // Should have smoothly caught up close to target within 2 seconds
            precondition(abs(prev2 - (m2 - frameDt)) < 0.18, "danmaku failed to converge smoothly: \(prev2) vs \(m2 - frameDt)")

            // 10c. Steady 3.0x & 4.0x with 20ms dispatch latency + targetTimestamp: zero freezes and zero jumps
            for fastSpeed in [2.0, 3.0, 4.0] {
                var cf = DanmakuSmoothClock()
                var wf = 400.0
                var mf = 10.0
                var pubW = wf
                cf.sync(mediaTime: mf, isPlaying: true, isBuffering: false, speed: fastSpeed, wallTime: wf, mediaWallTime: wf, timelineID: 3)
                var prevF = cf.sample(at: wf + frameDt)
                for _ in 1...240 {
                    wf += frameDt
                    mf += frameDt * fastSpeed
                    if wf - pubW >= 0.10 {
                        pubW = wf
                        let capW = wf - 0.020
                        cf.sync(mediaTime: mf - 0.020 * fastSpeed, isPlaying: true, isBuffering: false, speed: fastSpeed, wallTime: wf, mediaWallTime: capW, timelineID: 3)
                    }
                    let d = cf.sample(at: wf + frameDt)
                    let delta = d - prevF
                    let exp = frameDt * fastSpeed
                    precondition(delta >= exp * 0.70 && delta <= exp * 1.45, "unstable clock at \(fastSpeed)x: delta=\(delta) exp=\(exp)")
                    prevF = d
                }
            }

            // 10d. realignWhenHidden advances clock cleanly after an empty danmaku gap
            var ch = DanmakuSmoothClock()
            ch.sync(mediaTime: 10.0, isPlaying: true, isBuffering: false, speed: 1.0, wallTime: 500.0, timelineID: 4)
            ch.sync(mediaTime: 25.0, isPlaying: true, isBuffering: false, speed: 1.0, wallTime: 515.0, timelineID: 4)
            ch.realignWhenHidden(at: 515.05)
            precondition(abs(ch.displayMediaTime - 25.05) < 1e-6)
        }
        print("PASS Round 15+ seek verify, PlaySessionId matchKey, resume policy, subtitle tie-break, bitrate, season fallback, registry lifecycle, speed scale & smooth danmaku clock")
    }
}
