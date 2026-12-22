import Foundation

@main
struct NetworkCheck {
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        let base = CommandLine.arguments[1]
        func url(_ name: String) -> URL { URL(string: base + "/" + name + ".mkv")! }
        let player = MPVController()
        var restarts = 0
        player.onPlaybackRestart = { _, time in
            restarts += 1
            print("restart", time)
        }
        func waitFor(_ name: String, attempts: Int = 350, _ ok: () -> Bool) async throws {
            for _ in 0..<attempts {
                if ok() { print("PASS", name); return }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            print("FAIL", name, player.timePos, player.pendingPosition as Any, player.isBuffering,
                  player.errorMessage as Any, player.errorDetail as Any)
            exit(1)
        }
        let budget = { RangeStream.Preview.byteBudget(bitrate: $0, size: $1, duration: $2) }
        let mib = 1024 * 1024
        precondition(budget(20_000_000, nil, 0) == 25_000_000)
        precondition(budget(Int.max, nil, 0) == 64 * mib)
        precondition(budget(1_000_000, nil, 0) == 4 * mib)
        precondition(budget(nil, 900_000_000, 900) == 10_000_000)
        precondition(budget(nil, nil, 0) == 16 * mib)
        precondition(RangeStream.Preview.byteBudget(bitrate: 20_000_000, size: nil, duration: 1800, startPosition: 600) == RangeStream.firstPage)
        let preview = RangeStream.Preview(url: url("preview"), allowSelfSigned: false,
                                          bitrate: 4_000_000, size: nil, duration: 180)
        try await waitFor("verified next episode prefix") { preview.snapshot() != nil }
        let seed = preview.snapshot()
        player.load(url: url("preview"), useRanges: true, seed: seed)
        try await waitFor("start using prefetched bytes") { player.hasLoadedFile && player.timePos > 0.1 }
        player.seek(to: 16)
        try await waitFor("forward to 16s") { player.pendingPosition == nil && player.timePos >= 16 }
        player.seek(to: 3)
        try await waitFor("back 13s from cache") {
            player.pendingPosition == nil && (2.8...4).contains(player.timePos)
        }
        player.load(url: url("redirect"), useRanges: true, seed: seed)
        try await waitFor("startup") { player.hasLoadedFile && player.timePos > 0.1 }
        player.setPaused(true)
        try await Task.sleep(nanoseconds: 100_000_000)
        let frozen = player.timePos
        let epoch = player.timelineID
        for target in [80.0, 110.0, 165.0] { player.seek(to: target) }
        try await Task.sleep(nanoseconds: 160_000_000)
        print("seeking", player.timePos, player.pendingPosition as Any, player.isBuffering)
        guard player.pendingPosition == 165, player.timePos == frozen, player.isBuffering else { exit(2) }
        try await waitFor("coalesced uncached seek while paused") {
            player.pendingPosition == nil && player.timelineID == epoch + 1 && player.isPaused && abs(player.timePos - 165) < 0.2
        }
        player.seek(to: 1.5)
        try await waitFor("confirmed backward seek") { player.pendingPosition == nil && abs(player.timePos - 1.5) < 0.3 }
        player.setPaused(false)
        try await waitFor("resume") { player.timePos > 1.9 }
        for name in ["ignored", "wrong"] {
            let previous = restarts
            player.load(url: url(name), useRanges: true)
            try await waitFor("reject \(name) response") { player.errorMessage != nil }
            guard restarts == previous else { exit(3) }
        }
        player.load(url: url("bad-seek"), useRanges: true)
        try await waitFor("startup before failing seek") { player.hasLoadedFile && player.timePos > 0.1 }
        player.setPaused(true)
        try await Task.sleep(nanoseconds: 120_000_000)
        let beforeFailure = player.timePos
        let beforeID = player.timelineID
        player.seek(to: 165)
        try await waitFor("invalid range preserves confirmed progress") {
            player.errorMessage != nil && player.timePos == beforeFailure && player.timelineID == beforeID &&
                player.failedTarget == 165 && player.pauseIntent && !player.isBuffering
        }
        player.load(url: url("blocked"), useRanges: true)
        try await Task.sleep(nanoseconds: 180_000_000)
        let start = Date()
        player.load(url: url("retry"), useRanges: true)
        try await waitFor("cancel blocked load and recover from HTTP 503") { player.hasLoadedFile && player.timePos > 0.1 }
        guard Date().timeIntervalSince(start) < 4 else { exit(4) }
        let subs = (0..<12).map { index in
            ExternalSubtitleTrack(title: "Track \(index)", language: "en", url: URL(string: "\(base)/\(index).srt")!,
                                  headers: [:], allowSelfSigned: false)
        }
        player.load(url: url("idle"), autoSelectSubtitle: false, externalSubtitles: subs, useRanges: true)
        player.setPaused(true)
        try await waitFor("slow first byte without reconnect, honor pause during load", attempts: 750) {
            player.hasLoadedFile && player.isPaused && player.subtitleTracks.count == 12 && !player.audioTracks.isEmpty
        }
        player.selectSubtitleTrack(-4)
        try await waitFor("load only requested subtitle") { player.currentSubtitleId > 0 }

        // Round 15 loopback HTTP checks:
        // A. PlaySessionId rotation reuse + different MediaSourceId rejection + ETag mismatch guard
        let baseOrigin = URL(string: base)!
        let sessPreviewURL = URL(string: "\(base)/session-next.mkv?MediaSourceId=src1&PlaySessionId=p1&api_key=tok1")!
        let sessFormalURL = URL(string: "\(base)/session-next.mkv?MediaSourceId=src1&PlaySessionId=f2&api_key=tok1")!
        let sessOtherSrcURL = URL(string: "\(base)/session-next.mkv?MediaSourceId=src2&PlaySessionId=f3&api_key=tok1")!
        let sessChangedETagURL = URL(string: "\(base)/session-next.mkv?MediaSourceId=src1&PlaySessionId=f4&api_key=tok1&etag=v2")!
        let sessPreviewKey = RangeStream.sameOriginStaticMatchKey(for: sessPreviewURL, serverOrigin: baseOrigin, itemId: "e5", mediaSourceId: "src1", isTranscoding: false)
        let sessFormalKey = RangeStream.sameOriginStaticMatchKey(for: sessFormalURL, serverOrigin: baseOrigin, itemId: "e5", mediaSourceId: "src1", isTranscoding: false)
        let sessOtherKey = RangeStream.sameOriginStaticMatchKey(for: sessOtherSrcURL, serverOrigin: baseOrigin, itemId: "e5", mediaSourceId: "src2", isTranscoding: false)
        let sessPreview = RangeStream.Preview(url: sessPreviewURL, allowSelfSigned: false, bitrate: 4_000_000, size: nil, duration: 180, matchKey: sessPreviewKey)
        try await waitFor("session preview ready") { sessPreview.snapshot() != nil }
        let sessSeed = sessPreview.snapshot()
        // Same source, different PlaySessionId -> MUST reuse seed (byte 0 NOT re-requested)
        player.load(url: sessFormalURL, useRanges: true, seed: sessSeed, seedMatchKey: sessFormalKey)
        try await waitFor("reuse seed across PlaySessionId") { player.hasLoadedFile && player.timePos > 0.1 }
        player.seek(to: 35)
        try await waitFor("advance past reused seed into formal stream") { player.pendingPosition == nil && player.timePos >= 35 }
        // Different MediaSourceId -> MUST NOT reuse seed (triggers second byte-0 request)
        player.load(url: sessOtherSrcURL, useRanges: true, seed: sessSeed, seedMatchKey: sessOtherKey)
        try await waitFor("reject seed for different mediaSourceId") { player.hasLoadedFile && player.timePos > 0.1 }
        // Strong ETag change on follow-up range after seed reuse -> fails with "changed media"
        let etagPrevURL = URL(string: "\(base)/etag-change.mkv?MediaSourceId=src1&PlaySessionId=e1&api_key=tok1")!
        let etagFormURL = URL(string: "\(base)/etag-change.mkv?MediaSourceId=src1&PlaySessionId=e2&api_key=tok1")!
        let etagPrevKey = RangeStream.sameOriginStaticMatchKey(for: etagPrevURL, serverOrigin: baseOrigin, itemId: "e5", mediaSourceId: "src1", isTranscoding: false)
        let etagFormKey = RangeStream.sameOriginStaticMatchKey(for: etagFormURL, serverOrigin: baseOrigin, itemId: "e5", mediaSourceId: "src1", isTranscoding: false)
        let etagPreview = RangeStream.Preview(url: etagPrevURL, allowSelfSigned: false, bitrate: 4_000_000, size: nil, duration: 180, matchKey: etagPrevKey)
        try await waitFor("etag preview ready") { etagPreview.snapshot() != nil }
        player.load(url: etagFormURL, useRanges: true, seed: etagPreview.snapshot(), seedMatchKey: etagFormKey)
        try await waitFor("etag mismatch fails with changed media") { player.errorDetail == "changed media" }
        let sessChangedKey = RangeStream.sameOriginStaticMatchKey(for: sessChangedETagURL, serverOrigin: baseOrigin, itemId: "e5", mediaSourceId: "src1", isTranscoding: false)
        precondition(sessChangedKey != sessPreviewKey)

        // B. Slow preview timeout retains validated partial prefix; invalid range / cancelled preview returns nil
        let slowPreview = RangeStream.Preview(url: url("slow-preview"), allowSelfSigned: false, bitrate: 8_000_000, size: nil, duration: 180, resourceTimeout: 0.9)
        try await Task.sleep(nanoseconds: 1_300_000_000)
        guard let partialSeed = slowPreview.snapshot(allowPartial: true), partialSeed.byteCount >= 262_144 else {
            print("FAIL slow preview timeout did not retain validated partial bytes")
            exit(5)
        }
        print("PASS slow preview timeout retained \(partialSeed.byteCount) validated bytes")
        let badPreview = RangeStream.Preview(url: url("wrong"), allowSelfSigned: false, bitrate: 4_000_000, size: nil, duration: 180)
        try await Task.sleep(nanoseconds: 250_000_000)
        precondition(badPreview.snapshot(allowPartial: true) == nil)

        // C. Deep resume point caps preview to 1 MiB container header
        let resumePreview = RangeStream.Preview(url: url("resume-preview"), allowSelfSigned: false, bitrate: 20_000_000, size: nil, duration: 1800, startPosition: 600)
        try await waitFor("resume header preview ready") { resumePreview.snapshot() != nil }
        precondition(resumePreview.snapshot()?.byteCount == RangeStream.firstPage)

        // D. Slow remote external subtitle auto-selection & manual disable override protection
        let slowSub = ExternalSubtitleTrack(
            title: "简体中文", language: "chs",
            url: URL(string: "\(base)/slow-sub.srt")!,
            headers: [:], allowSelfSigned: false, fileExtension: "srt"
        )
        player.load(url: url("media"), autoSelectSubtitle: true, preferredSubtitleLanguage: .simplifiedChinese, externalSubtitles: [slowSub], useRanges: true)
        try await waitFor("auto-selected slow remote subtitle") { player.hasLoadedFile && player.currentSubtitleId > 0 }
        player.load(url: url("media"), autoSelectSubtitle: true, preferredSubtitleLanguage: .simplifiedChinese, externalSubtitles: [slowSub], useRanges: true)
        try await waitFor("file loaded before manual sub off") { player.hasLoadedFile }
        player.selectSubtitleTrack(nil)
        try await Task.sleep(nanoseconds: 600_000_000)
        guard player.currentSubtitleId <= 0 else {
            print("FAIL manual subtitle off was overridden by late remote subtitle:", player.currentSubtitleId)
            exit(6)
        }
        print("PASS slow remote subtitle auto-selection and manual disable guard")

        if CommandLine.arguments.count > 2 {
            player.load(url: url("indexed"), startPosition: 3, useRanges: true)
            try await waitFor("indexed MKV resume") { player.hasLoadedFile && player.timePos > 3 }
            player.seek(to: 81)
            try await waitFor("MKV cues and uncached video seek") {
                player.pendingPosition == nil && player.timePos > 81 && player.timePos < 83 && !player.isBuffering
            }
            // E. Real local HLS (5s segments) seek in both paused and playing states settles quickly (< 3s)
            let hlsURL = URL(string: "\(base)/hls/index.m3u8")!
            player.load(url: hlsURL, useRanges: false, paused: true)
            try await waitFor("HLS paused startup") { player.hasLoadedFile && player.isPaused }
            player.seek(to: 12.5, exact: true)
            try await waitFor("HLS paused seek settles without 14s timeout", attempts: 200) {
                player.pendingPosition == nil && player.errorMessage == nil && player.timePos >= 5
            }
            player.setPaused(false)
            player.seek(to: 22.5, exact: true)
            try await waitFor("HLS playing seek settles without 14s timeout", attempts: 200) {
                player.pendingPosition == nil && player.errorMessage == nil && player.timePos >= 15
            }
            var earlyEOF = false
            player.onEOFReached = { sid in
                guard !MPVController.isNaturalEnd(position: player.timePos, duration: player.duration, live: false) else { return }
                earlyEOF = true
                player.reportInterruption(sid)
            }
            player.load(url: url("truncated"), useRanges: true)
            try await waitFor("truncated MKV is interrupted, not played") {
                earlyEOF && player.timePos < 5 && player.duration > 80 && player.errorMessage != nil
            }
            player.onEOFReached = nil
        }
        player.shutdown()
        try await Task.sleep(nanoseconds: 250_000_000)
    }
}
