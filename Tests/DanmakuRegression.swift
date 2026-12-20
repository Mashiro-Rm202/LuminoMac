import Foundation

/// These fixtures never reach a real comment service.
private final class DanmakuFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let body: String
        switch url.path {
        case "/x/web-interface/view":
            body = #"{"data":{"cid":1,"title":"test","pages":[{"cid":1,"page":1},{"cid":2,"page":2,"part":"second"}]}}"#
        case "/pgc/view/web/season":
            body = #"{"result":{"episodes":[{"id":1,"cid":1}]}}"#
        case "/1.xml":
            body = #"<i><d p="1,1,25,1">first</d></i>"#
        case "/2.xml":
            body = #"<i><d p="1,1,25,1">second</d></i>"#
        case "/barrage/base/long":
            let pieces = (0...240).map { "\"\($0)\":{\"segment_start\":\($0 * 30000),\"segment_name\":\"\($0)\"}" }
            body = "{\"segment_index\":{" + pieces.joined(separator: ",") + "}}"
        case "/barrage/base/malformed":
            body = #"{"segment_index":{"0":{"segment_name":"0"},"1":{},"2":{"segment_name":"2"}}}"#
        case "/barrage/segment/malformed/0", "/barrage/segment/malformed/2":
            body = #"{"barrage_list":[{"content":"overlap","id":"same","time_offset":3}]}"#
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
        func candidate(_ id: String, title: String = "Test") -> DanmakuCandidate {
            DanmakuCandidate(id: id, platform: "qq", platformLabel: "腾讯", title: title, subtitle: "",
                             episodeTitle: nil, episodeNumber: 3, targetId: id, extraId: nil)
        }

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
    }
}
