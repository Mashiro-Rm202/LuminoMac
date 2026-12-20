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
        func waitFor(_ name: String, _ ok: () -> Bool) async throws {
            for _ in 0..<350 {
                if ok() { print("PASS", name); return }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            print("FAIL", name, player.timePos, player.pendingPosition as Any, player.isBuffering,
                  player.errorMessage as Any, player.errorDetail as Any)
            exit(1)
        }
        player.load(url: url("redirect"), useRanges: true)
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
        try await waitFor("resume after idle timeout, honor pause during load") {
            player.hasLoadedFile && player.isPaused && player.subtitleTracks.count == 12 && !player.audioTracks.isEmpty
        }
        player.selectSubtitleTrack(-4)
        try await waitFor("load only requested subtitle") { player.currentSubtitleId > 0 }
        if CommandLine.arguments.count > 2 {
            player.load(url: url("indexed"), startPosition: 3, useRanges: true)
            try await waitFor("indexed MKV resume") { player.hasLoadedFile && player.timePos > 3 }
            player.seek(to: 81)
            try await waitFor("MKV cues and uncached video seek") {
                player.pendingPosition == nil && player.timePos > 81 && player.timePos < 83 && !player.isBuffering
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
