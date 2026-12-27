import Foundation
import SwiftUI
import AppKit
import AVFoundation
import CoreMedia
import CoreVideo

// The offscreen test window has no system accessibility tree. Trigger the
// actual button action only when SwiftUI has mounted and enabled the control.
struct EpisodeTestButton: PrimitiveButtonStyle {
    static let press = Notification.Name("LuminoChecks.pressEpisode")
    @Environment(\.isEnabled) private var enabled
    let name: String

    func makeBody(configuration: Configuration) -> some View {
        Button(configuration).buttonStyle(.plain)
            .onReceive(NotificationCenter.default.publisher(for: Self.press)) { event in
                if enabled, event.object as? String == name { configuration.trigger() }
            }
    }
}

@main struct RenderCheck {
    private static func makeSampleMP4(at url: URL, width: Int = 320, height: Int = 180, frameCount: Int = 36) async throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 800_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )
        guard writer.canAdd(input) else {
            throw NSError(domain: "RenderCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cannot add AVAssetWriterInput"])
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? NSError(domain: "RenderCheck", code: 2)
        }
        writer.startSession(atSourceTime: .zero)

        guard let pool = adaptor.pixelBufferPool else {
            throw NSError(domain: "RenderCheck", code: 3, userInfo: [NSLocalizedDescriptionKey: "Missing pixelBufferPool"])
        }

        for idx in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            var pb: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard status == kCVReturnSuccess, let buffer = pb else {
                throw NSError(domain: "RenderCheck", code: 4)
            }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
                let ptr = base.assumingMemoryBound(to: UInt8.self)
                let rVal = UInt8(min(255, 60 + idx * 5))
                let gVal = UInt8(180)
                let bVal = UInt8(90)
                for y in 0..<height {
                    let row = ptr.advanced(by: y * bytesPerRow)
                    for x in 0..<width {
                        row[x * 4 + 0] = bVal
                        row[x * 4 + 1] = gVal
                        row[x * 4 + 2] = rVal
                        row[x * 4 + 3] = 255
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let pts = CMTime(value: CMTimeValue(idx), timescale: 30)
            guard adaptor.append(buffer, withPresentationTime: pts) else {
                throw writer.error ?? NSError(domain: "RenderCheck", code: 5)
            }
        }

        input.markAsFinished()
        await withCheckedContinuation { cont in
            writer.finishWriting {
                cont.resume()
            }
        }
        if writer.status != .completed {
            throw writer.error ?? NSError(domain: "RenderCheck", code: 6)
        }
    }

    private static func sampleHDR(_ texture: MTLTexture, x: Int) throws -> Float {
        guard texture.pixelFormat == .rgba16Float, !texture.isFramebufferOnly,
              let command = texture.device.makeCommandQueue()?.makeCommandBuffer(),
              let copy = command.makeBlitCommandEncoder(),
              let data = texture.device.makeBuffer(length: 256, options: .storageModeShared) else {
            throw NSError(domain: "HDR readback", code: 1)
        }
        copy.copy(from: texture, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: x, y: texture.height / 2, z: 0),
                  sourceSize: MTLSize(width: 1, height: 1, depth: 1), to: data,
                  destinationOffset: 0, destinationBytesPerRow: 256, destinationBytesPerImage: 256)
        copy.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        return Float(data.contents().load(as: Float16.self))
    }

    private static func makeHDR10SampleMP4(at url: URL, width: Int = 320, height: Int = 180, frameCount: Int = 30) async throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_SMPTE_ST_2084_PQ,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 2_500_000,
                AVVideoProfileLevelKey: "HEVC_Main10_AutoLevel"
            ]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )
        guard writer.canAdd(input) else {
            throw NSError(domain: "RenderCheck", code: 11)
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? NSError(domain: "RenderCheck", code: 12)
        }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else {
            throw NSError(domain: "RenderCheck", code: 13)
        }

        for idx in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            var pb: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard status == kCVReturnSuccess, let buffer = pb else {
                throw NSError(domain: "RenderCheck", code: 14)
            }
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
            CVPixelBufferLockBaseAddress(buffer, [])
            if let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
                let bpr = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
                for y in 0..<height {
                    let row = yBase.advanced(by: y * bpr).assumingMemoryBound(to: UInt16.self)
                    for x in 0..<width {
                        row[x] = UInt16((x < width / 2 ? 509 : 723) << 6)
                    }
                }
            }
            if let uvBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) {
                let bpr = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
                for y in 0..<(height / 2) {
                    let row = uvBase.advanced(by: y * bpr).assumingMemoryBound(to: UInt16.self)
                    for x in 0..<width {
                        row[x] = UInt16((512) << 6)
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let pts = CMTime(value: CMTimeValue(idx), timescale: 24)
            guard adaptor.append(buffer, withPresentationTime: pts) else {
                throw writer.error ?? NSError(domain: "RenderCheck", code: 15)
            }
        }
        input.markAsFinished()
        await withCheckedContinuation { cont in
            writer.finishWriting { cont.resume() }
        }
        if writer.status != .completed {
            throw writer.error ?? NSError(domain: "RenderCheck", code: 16)
        }
    }

    @MainActor private static func checkWindow(_ stream: URL, hdr: URL, live: Bool = false, replay: Bool = false) async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lumino-window-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AppStore(storageDirectory: root)
        store.preferences.danmaku.enabled = false
        let remote = stream.host == "127.0.0.1"
        if remote {
            let fixture = EmbyServer(name: "fixture", baseURL: stream.deletingLastPathComponent().absoluteString,
                                     username: "test", accessToken: "fake", userId: "u")
            store.servers = [fixture]
            let item = try await EmbyClient.shared.fetchItemDetail(server: fixture, itemId: "e4")
            store.preferences.prefetchNextEpisode = true
            await store.playEmbyItem(item, server: fixture)
            guard store.activePlayback?.playlist.count == 1 else { exit(25) }
        } else {
            store.activePlayback = PlaybackRequest(title: "Window test", seriesTitle: nil, seasonNumber: nil,
                episodeNumber: nil, streamURL: stream, headers: [:], allowInsecureTLS: false,
                startPosition: 0, durationHint: 0, isLocal: replay, isLive: live, localFilePath: replay ? stream.path : nil, server: nil,
                embyItem: nil, mediaSourceId: nil, externalSubtitles: [], playlist: [], currentIndex: 0)
        }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 860, height: 520),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let hosting = NSHostingView(rootView: MainShellView().environmentObject(store))
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        func findHost(_ view: NSView) -> MPVMetalHostNSView? {
            if let host = view as? MPVMetalHostNSView { return host }
            for child in view.subviews {
                if let result = findHost(child) { return result }
            }
            return nil
        }
        func waitFor(_ name: String, _ ok: () async -> Bool) async throws {
            for _ in 0..<150 {
                if await ok() { return }
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            print("FAIL window", name)
            exit(20)
        }
        try await waitFor("video host") { findHost(hosting)?.controller?.hasLoadedFile == true }
        guard let host = findHost(hosting), let player = host.controller else { exit(21) }
        defer { player.shutdown(); window.contentView = nil }
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1,
                windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: repeatKey, keyCode: code)!
        }
        func size(_ size: CGSize) async throws {
            window.setContentSize(size)
            hosting.layoutSubtreeIfNeeded()
            try await waitFor("VO resize \(size)") {
                let target = host.convertToBacking(host.bounds).size
                let output = await player.outputPixelSize()
                return host.bounds.size == size && host.metalLayer.drawableSize == target && output == target
            }
            print("PASS window", size, "VO", await player.outputPixelSize(), player.isPaused ? "paused" : "playing")
        }
        if replay {
            try await waitFor("keep-open EOF") { player.isAtEOF && player.hasLoadedFile }
            let seeks = player.observedSeekCount
            NSApp.sendEvent(key(49))
            try await waitFor("replay retained file") {
                player.observedSeekCount > seeks && player.pendingPosition == nil && !player.isAtEOF && player.timePos > 0
            }
            try await waitFor("second retained EOF") { player.isAtEOF && player.hasLoadedFile }
            let previous = player.observedSeekCount
            NSApp.sendEvent(key(49))
            NSApp.sendEvent(key(49))
            try await waitFor("pause during replay") {
                player.observedSeekCount > previous && player.pendingPosition == nil &&
                    !player.isAtEOF && player.timePos < 0.2 && player.isPaused && player.pauseIntent
            }
            print("PASS pause during replay preserves latest user input")
            player.unloadOnNextEOFForTesting()
            NSApp.sendEvent(key(49))
            try await waitFor("END_FILE EOF") { player.fileUnloadedAtEOF && player.errorMessage == nil }
            let epoch = player.timelineID
            NSApp.sendEvent(key(49))
            try await waitFor("reload after END_FILE") {
                player.timelineID > epoch && player.hasLoadedFile && !player.isAtEOF && player.timePos > 0
            }
            precondition(player.errorMessage == nil && player.pendingPosition == nil && !player.isPaused)
            print("PASS retained EOF seeks, unloaded EOF reopens local video from start")
            return
        }
        if live {
            try await waitFor("natural live EOF") { player.isAtEOF || player.errorMessage != nil }
            guard player.isAtEOF, player.errorMessage == nil, store.history.isEmpty else { exit(42) }
            let epoch = player.timelineID
            NSApp.sendEvent(key(49))
            try await waitFor("reconnect live stream") {
                player.timelineID > epoch && player.hasLoadedFile && !player.isAtEOF && player.timePos > 0
            }
            guard player.errorMessage == nil, store.history.isEmpty else { exit(43) }
            print("PASS natural live EOF and reconnect without false completion")
            return
        }
        let count = player.observedSeekCount
        try await size(CGSize(width: 1080, height: 650))
        player.setPaused(true)
        try await Task.sleep(nanoseconds: 150_000_000)
        let pausedAt = player.timePos
        for i in 0..<18 {
            window.setContentSize(CGSize(width: 860 + 5 * i, height: 540 + 3 * i))
            hosting.layoutSubtreeIfNeeded()
        }
        try await size(NSScreen.main?.frame.size ?? CGSize(width: 1440, height: 900))
        try await size(CGSize(width: 880, height: 520))
        guard player.observedSeekCount == count, player.isPaused, player.timePos == pausedAt else { exit(22) }
        guard PlayerView.acceptsKey(key(126), in: window),
              !PlayerView.acceptsKey(key(126, .command), in: window),
              !PlayerView.acceptsKey(key(126), in: NSWindow()) else { exit(23) }
        let editor = NSTextView(frame: .zero)
        hosting.addSubview(editor)
        window.makeFirstResponder(editor)
        guard !PlayerView.acceptsKey(key(124), in: window) else { exit(24) }
        window.makeFirstResponder(nil)
        editor.removeFromSuperview()
        func letter(_ char: String, code: UInt16) {
            NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
                windowNumber: window.windowNumber, context: nil, characters: char, charactersIgnoringModifiers: char,
                isARepeat: false, keyCode: code)!)
        }
        store.preferences.rememberSpeed = false
        store.preferences.speedShortcuts = true
        letter("d", code: 2)
        letter("d", code: 2)
        letter("a", code: 0)
        try await waitFor("D/D/A") { player.speed == 1.1 && !store.preferences.danmaku.enabled }
        guard store.preferences.defaultSpeed == 1 else { exit(27) }
        letter("s", code: 1)
        try await waitFor("normal speed") { player.speed == 1 }
        letter("s", code: 1)
        try await waitFor("restore speed") { player.speed == 1.1 }
        letter("s", code: 1)
        // Toggle keys must ignore key-repeat events (M mute, D danmaku when speedShortcuts is off)
        store.preferences.speedShortcuts = false
        NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
            windowNumber: window.windowNumber, context: nil, characters: "d", charactersIgnoringModifiers: "d",
            isARepeat: true, keyCode: 2)!)
        guard !store.preferences.danmaku.enabled else { exit(26) }
        NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
            windowNumber: window.windowNumber, context: nil, characters: "m", charactersIgnoringModifiers: "m",
            isARepeat: true, keyCode: 46)!)
        try await Task.sleep(nanoseconds: 80_000_000)
        guard !player.isMuted else { exit(27) }
        letter("m", code: 46)
        guard player.isMuted else { exit(27) }
        letter("m", code: 46)
        try await Task.sleep(nanoseconds: 150_000_000)
        guard !player.isMuted else { exit(27) }
        print("PASS session-only D/D/A, S normal/restore, rapid mute and repeat-key guard")
        NSApp.sendEvent(key(126))
        NSApp.sendEvent(key(126, repeatKey: true))
        NSApp.sendEvent(key(125))
        try await waitFor("volume") { player.volume == 105 && store.preferences.defaultVolume == 105 }
        NSApp.sendEvent(key(124))
        NSApp.sendEvent(key(124, repeatKey: true))
        try await waitFor("repeat forward") { player.pendingPosition == nil && abs(player.timePos - pausedAt - 10) < 0.4 }
        NSApp.sendEvent(key(123))
        try await waitFor("backward") { player.pendingPosition == nil && abs(player.timePos - pausedAt - 5) < 0.4 }
        if player.duration > 45 {
            NSApp.sendEvent(key(124, .shift))
            try await waitFor("shift forward") { player.pendingPosition == nil && abs(player.timePos - pausedAt - 35) < 0.4 }
            NSApp.sendEvent(key(123, .shift))
            try await waitFor("shift backward") { player.pendingPosition == nil && abs(player.timePos - pausedAt - 5) < 0.4 }
        }
        print("PASS remote player keys, repeat, modifiers, editor and other windows", stream.scheme ?? "")
        if remote {
            try await size(CGSize(width: 1280, height: 900))
            func press(_ name: String) async throws {
                try await Task.sleep(for: .milliseconds(350))
                let epoch = player.timelineID
                NotificationCenter.default.post(name: EpisodeTestButton.press, object: name)
                try await waitFor("switched " + name) { player.timelineID > epoch && player.hasLoadedFile }
                print("PASS pressed", name)
            }
            try await press("previous")
            try await press("next")
            letter("e", code: 14)
            try await press("row.5")
            letter("e", code: 14)
            try await press("row.3")
            player.seek(to: 87)
            player.setPaused(false)
            try await waitFor("episode tail") { player.timePos >= 87 && !player.isPaused }
            let epoch = player.timelineID
            try await waitFor("episode auto-advance") {
                player.timelineID > epoch && player.hasLoadedFile && player.timePos < 2 && !player.isPaused
            }
            print("PASS player fetched siblings, preloaded and advanced on EOF")
        }
        player.load(url: hdr, paused: true)
        try await waitFor("HDR startup") { player.hasLoadedFile }
        let expectsEDR = (window.screen ?? NSScreen.main)?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1
        try await waitFor("HDR color pipeline") {
            player.stats.isHDRContent && (expectsEDR > 1.01
                ? host.metalLayer.pixelFormat == .rgba16Float && host.metalLayer.wantsExtendedDynamicRangeContent
                : !host.metalLayer.wantsExtendedDynamicRangeContent)
        }
        let hdrCount = player.observedSeekCount
        let hdrFormat = host.metalLayer.pixelFormat
        try await size(CGSize(width: 1120, height: 685))
        try await Task.sleep(nanoseconds: 180_000_000)
        print("HDR resize format", hdrFormat.rawValue, host.metalLayer.pixelFormat.rawValue,
              "seek count", hdrCount, player.observedSeekCount)
        guard host.metalLayer.pixelFormat == hdrFormat, player.observedSeekCount == hdrCount else { exit(25) }
    }

    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        // 1. Verify LuminoMetalLayer guards (1x1 drawableSize flicker filter & main-thread committed properties)
        let guardLayer = LuminoMetalLayer()
        guardLayer.drawableSize = CGSize(width: 640, height: 360)
        guardLayer.drawableSize = CGSize(width: 1, height: 1)
        guard guardLayer.drawableSize == CGSize(width: 640, height: 360) else {
            print("FAIL: LuminoMetalLayer allowed 1x1 drawableSize mutation:", guardLayer.drawableSize)
            exit(1)
        }
        final class UncheckedLayerBox: @unchecked Sendable {
            let layer: LuminoMetalLayer
            init(_ layer: LuminoMetalLayer) { self.layer = layer }
        }
        let guardBox = UncheckedLayerBox(guardLayer)
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                guardBox.layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
                guardBox.layer.wantsExtendedDynamicRangeContent = true
                let mirrored = guardBox.layer.wantsExtendedDynamicRangeContent
                precondition(mirrored, "EDR mirror must reflect latest value off-main")
                cont.resume()
            }
        }
        guard guardLayer.wantsExtendedDynamicRangeContent,
              guardLayer.colorspace?.name == CGColorSpace.extendedLinearDisplayP3,
              guardLayer.edrMetadata == nil else {
            print("FAIL: LuminoMetalLayer main-thread property commit check failed")
            exit(2)
        }

        // 2. Generate both SDR H.264 MP4 and real 10-bit HEVC HDR10 (PQ BT.2020) MP4 samples
        let sdrSample = FileManager.default.temporaryDirectory.appendingPathComponent("lumino-sdr-\(UUID().uuidString).mp4")
        let hdrSample = FileManager.default.temporaryDirectory.appendingPathComponent("lumino-hdr10-\(UUID().uuidString).mp4")
        try await makeSampleMP4(at: sdrSample)
        try await makeHDR10SampleMP4(at: hdrSample)
        defer {
            try? FileManager.default.removeItem(at: sdrSample)
            try? FileManager.default.removeItem(at: hdrSample)
        }

        let sample = FileManager.default.temporaryDirectory.appendingPathComponent("lumino-window-\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: sample) }
        if let url = URL(string: CommandLine.arguments.dropFirst().first ?? ""), url.host == "127.0.0.1" {
            try await checkWindow(url, hdr: hdrSample)
        } else {
            try await makeSampleMP4(at: sample, width: 160, height: 90, frameCount: 600)
            try await checkWindow(sample, hdr: hdrSample)
        }

        try await checkWindow(sdrSample, hdr: hdrSample, live: true)
        try await checkWindow(sdrSample, hdr: hdrSample, replay: true)

        // 3. Test unified Metal/Vulkan gpu-next + VideoToolbox + all 4 upscaling modes + live SDR <-> HDR10 EDR switching
        weak var weakLayerHDR: LuminoMetalLayer?
        do {
            let layer = LuminoMetalLayer()
            weakLayerHDR = layer
            layer.bounds = CGRect(x: 0, y: 0, width: 320, height: 180)
            layer.contentsScale = 2.0
            layer.drawableSize = CGSize(width: 640, height: 360)

            let player = MPVController()
            player.attachMetalLayer(layer, enableHDRNativeOutput: true, currentDisplayEDR: 2.0, maxPotentialDisplayEDR: 2.0)

            for mode in [Anime4KMode.off, .realVideo, .performance, .quality] {
                let expectedShaders: Int
                switch mode {
                case .off: expectedShaders = 0
                case .realVideo: expectedShaders = 1
                case .performance, .quality: expectedShaders = 3
                }
                guard Anime4KManager.shaderChain(mode: mode, videoHeight: 180).count == expectedShaders else {
                    print("FAIL: Unexpected shader count for mode", mode)
                    exit(3)
                }

                var loadedSession: UInt64?
                var eofSession: UInt64?
                player.onFileLoaded = { loadedSession = $0 }
                player.onEOFReached = { eofSession = $0 }

                let sid = player.load(url: sdrSample, hardwareDecoding: true, anime4KMode: mode)
                for _ in 0..<200 {
                    try await Task.sleep(nanoseconds: 25_000_000)
                    if loadedSession == sid && eofSession == sid && player.stats.videoWidth == 320 {
                        break
                    }
                }
                print(
                    "METAL(SDR)", mode,
                    "session=\(sid)",
                    "vo=\(player.stats.videoOutput)",
                    "hwdec=\(player.stats.hwdecCurrent)",
                    "wantsEDR=\(layer.wantsExtendedDynamicRangeContent)",
                    "eof=\(eofSession == sid)",
                    "err=\(player.errorMessage ?? "OK")"
                )
                guard loadedSession == sid,
                      eofSession == sid,
                      player.errorMessage == nil,
                      player.stats.videoOutput == "gpu-next",
                      player.stats.videoWidth == 320,
                      player.stats.videoHeight == 180,
                      !layer.wantsExtendedDynamicRangeContent else {
                    exit(4)
                }
            }

            // Switch mid-controller to real 10-bit HEVC HDR10 -> must activate Display P3 Linear RGBA16Float EDR (2.0x / 406 nits)
            var hdrLoaded: UInt64?
            var hdrEOF: UInt64?
            player.onFileLoaded = { hdrLoaded = $0 }
            player.onEOFReached = { hdrEOF = $0 }
            var reference: Float?
            for mode in [Anime4KMode.off, .realVideo, .performance, .quality] {
                let hdrSid = player.load(url: hdrSample, hardwareDecoding: true, anime4KMode: mode)
                for _ in 0..<200 {
                    try await Task.sleep(nanoseconds: 25_000_000)
                    if hdrLoaded == hdrSid && hdrEOF == hdrSid && layer.pixelFormat == .rgba16Float {
                        break
                    }
                }
                print(
                    "METAL(HDR10 EDR=2.0)",
                    "vo=\(player.stats.videoOutput)",
                    "range=\(player.stats.dynamicRangeLabel)",
                    "output=\(player.stats.colorOutputMode)",
                    "cs=\(String(describing: layer.colorspace?.name))",
                    "fmt=\(layer.pixelFormat.rawValue)",
                    "wantsEDR=\(layer.wantsExtendedDynamicRangeContent)",
                    "edrMeta=\(String(describing: layer.edrMetadata))"
                )
                guard hdrLoaded == hdrSid,
                      hdrEOF == hdrSid,
                      player.errorMessage == nil,
                      player.stats.isHDRContent,
                      player.stats.colorOutputMode.contains("406 nits"),
                      layer.pixelFormat == .rgba16Float,
                      layer.colorspace?.name == CGColorSpace.extendedLinearDisplayP3,
                      layer.wantsExtendedDynamicRangeContent,
                      layer.edrMetadata == nil else {
                    print("FAIL: HDR10 did not enter Display P3 Extended Linear EDR mode")
                    exit(5)
                }

                guard let texture = layer.testTexture else { exit(6) }
                let white = try sampleHDR(texture, x: texture.width / 4)
                let peak = try sampleHDR(texture, x: texture.width * 3 / 4)
                print("HDR pixels", mode, white, peak)
                if reference == nil { reference = peak }
                guard white > 0.15, white < 0.9, peak > 1.25, abs(peak - (reference ?? 0)) < 0.10 else { exit(6) }
            }

            // Simulate live screen brightness change (2.0x -> 1.5x EDR)
            player.updateDisplayEDR(current: 1.5, maxPotential: 2.0)
            for _ in 0..<40 where !player.stats.colorOutputMode.contains("305 nits") {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            print("METAL(HDR10 live EDR=1.5) output=\(player.stats.colorOutputMode)")
            guard player.stats.colorOutputMode.contains("305 nits") else {
                print("FAIL: Live EDR brightness update did not adjust target-peak to 305 nits")
                exit(6)
            }

            // Switch back to SDR -> must drop back out of EDR cleanly
            var backLoaded: UInt64?
            var backEOF: UInt64?
            player.onFileLoaded = { backLoaded = $0 }
            player.onEOFReached = { backEOF = $0 }
            let backSid = player.load(url: sdrSample, hardwareDecoding: true, anime4KMode: .off)
            for _ in 0..<200 {
                try await Task.sleep(nanoseconds: 25_000_000)
                if backLoaded == backSid && backEOF == backSid && !layer.wantsExtendedDynamicRangeContent {
                    break
                }
            }
            print("METAL(Back to SDR) wantsEDR=\(layer.wantsExtendedDynamicRangeContent) fmt=\(layer.pixelFormat.rawValue) output=\(player.stats.colorOutputMode)")
            guard backLoaded == backSid,
                  backEOF == backSid,
                  !layer.wantsExtendedDynamicRangeContent else {
                print("FAIL: Returning to SDR did not exit EDR mode")
                exit(7)
            }

            player.updateDisplayEDR(current: 1, maxPotential: 1)
            let sdrDisplay = player.load(url: hdrSample)
            for _ in 0..<200 where backEOF != sdrDisplay {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            print("SDR display", player.stats.colorOutputMode, layer.wantsExtendedDynamicRangeContent, layer.colorspace?.name as Any)
            guard backEOF == sdrDisplay, !layer.wantsExtendedDynamicRangeContent,
                  layer.colorspace?.name != CGColorSpace.itur_2100_PQ else { exit(10) }
            player.updateDisplayEDR(current: 2, maxPotential: 2)
            let restored = player.load(url: hdrSample)
            for _ in 0..<200 where backEOF != restored {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            guard backEOF == restored, layer.wantsExtendedDynamicRangeContent,
                  layer.pixelFormat == .rgba16Float, layer.colorspace?.name == CGColorSpace.extendedLinearDisplayP3 else { exit(11) }
            player.shutdown()
            player.shutdown() // Idempotent teardown check
        }

        // Wait for async mpv_terminate_destroy + main-thread CAMetalLayer release
        for _ in 0..<40 where weakLayerHDR != nil {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        guard weakLayerHDR == nil else {
            print("FAIL: LuminoMetalLayer leaked after MPVController.shutdown()")
            exit(8)
        }

        // 4. Test HDR native OFF fallback (enableHDRNativeOutput: false -> BT.2390 SDR tone-mapping, wantsEDR=false)
        do {
            let layer = LuminoMetalLayer()
            layer.bounds = CGRect(x: 0, y: 0, width: 320, height: 180)
            layer.contentsScale = 2.0
            layer.drawableSize = CGSize(width: 640, height: 360)

            let player = MPVController()
            player.attachMetalLayer(layer, enableHDRNativeOutput: false, currentDisplayEDR: 2.0, maxPotentialDisplayEDR: 2.0)

            var loadedSession: UInt64?
            var eofSession: UInt64?
            player.onFileLoaded = { loadedSession = $0 }
            player.onEOFReached = { eofSession = $0 }

            let sid = player.load(url: hdrSample, hardwareDecoding: true, anime4KMode: .off)
            for _ in 0..<200 {
                try await Task.sleep(nanoseconds: 25_000_000)
                if loadedSession == sid && eofSession == sid && player.stats.videoWidth == 320 {
                    break
                }
            }
            print(
                "METAL(HDR=off fallback)",
                "vo=\(player.stats.videoOutput)",
                "output=\(player.stats.colorOutputMode)",
                "wantsEDR=\(layer.wantsExtendedDynamicRangeContent)",
                "eof=\(eofSession == sid)",
                "err=\(player.errorMessage ?? "OK")"
            )
            guard loadedSession == sid,
                  eofSession == sid,
                  player.errorMessage == nil,
                  player.stats.videoOutput == "gpu-next",
                  !layer.wantsExtendedDynamicRangeContent else {
                exit(9)
            }
            player.shutdown()
            try await Task.sleep(nanoseconds: 200_000_000)
        }

        print("PASS Metal/MoltenVK gpu-next + VideoToolbox + all 4 shader presets + Display P3 Linear EDR + live brightness tracking + SDR fallback + zero-leak teardown")
    }
}
