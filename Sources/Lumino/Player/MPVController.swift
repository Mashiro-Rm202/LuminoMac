import Foundation
import Combine
import CLibMPV
import IOKit.pwr_mgt
import QuartzCore

struct MPVTrack: Identifiable, Hashable {
    let id: Int
    let type: String // video, audio, sub
    let title: String?
    let lang: String?
    let codec: String?
    let isSelected: Bool
    let isDefault: Bool
    let isExternal: Bool

    var displayName: String {
        var parts: [String] = []
        if let title, !title.isEmpty {
            parts.append(title)
        }
        if let lang, !lang.isEmpty {
            let formatted = Self.languageName(lang)
            if !parts.contains(where: { $0.localizedCaseInsensitiveContains(formatted) }) {
                parts.append(formatted)
            }
        }
        if parts.isEmpty {
            parts.append("轨道 #\(id)")
        }
        if let codec, !codec.isEmpty {
            parts.append("[\(codec.uppercased())]")
        }
        if isExternal {
            parts.append("外挂")
        }
        return parts.joined(separator: " · ")
    }

    private static func languageName(_ code: String) -> String {
        switch code.lowercased() {
        case "zh", "chi", "zho", "chs", "sc", "zh-cn", "zh-hans": return "简体中文"
        case "cht", "tc", "zh-tw", "zh-hk", "zh-hant": return "繁体中文"
        case "en", "eng", "en-us", "en-gb": return "英语"
        case "ja", "jpn": return "日语"
        case "ko", "kor": return "韩语"
        case "fr", "fre", "fra": return "法语"
        case "de", "ger", "deu": return "德语"
        case "es", "spa": return "西班牙语"
        case "und": return "未知语言"
        default: return code.uppercased()
        }
    }
}

struct MPVPlaybackStats: Equatable {
    var videoWidth: Int = 0
    var videoHeight: Int = 0
    var videoCodec: String = ""
    var audioCodec: String = ""
    var hwdecCurrent: String = ""
    var videoOutput: String = ""
    var videoColorTransfer: String = ""
    var videoColormatrix: String = ""
    var colorOutputMode: String = ""
    var fps: Double = 0
    var droppedFrames: Int = 0
    var cacheSpeedKBps: Double = 0
    var videoBitrateMbps: Double = 0

    var isHDRContent: Bool {
        let matrix = videoColormatrix.lowercased()
        let trc = videoColorTransfer.lowercased()
        return matrix.contains("dolby")
            || trc == "pq"
            || trc == "smpte2084"
            || trc == "hlg"
            || trc == "arib-std-b67"
    }

    var dynamicRangeLabel: String {
        let matrix = videoColormatrix.lowercased()
        let trc = videoColorTransfer.lowercased()
        if matrix.contains("dolby") {
            return "杜比视界 (Dolby Vision)"
        }
        if trc == "pq" || trc == "smpte2084" {
            return "HDR10 (PQ)"
        }
        if trc == "hlg" || trc == "arib-std-b67" {
            return "HLG HDR"
        }
        if !trc.isEmpty || videoWidth > 0 {
            return "SDR"
        }
        return "-"
    }

    var rendererLabel: String {
        switch videoOutput.lowercased() {
        case "gpu-next": return "gpu-next · Metal"
        case "": return "-"
        default: return videoOutput
        }
    }
}

enum VideoAspectMode: String, CaseIterable, Identifiable {
    case auto = "-1"
    case fill = "fill"
    case ratio16x9 = "16:9"
    case ratio4x3 = "4:3"
    case ratio21x9 = "2.35:1"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "原始比例"
        case .fill: return "全屏铺满"
        case .ratio16x9: return "16:9"
        case .ratio4x3: return "4:3"
        case .ratio21x9: return "2.35:1"
        }
    }
}

/// Independent lock-free-from-mpv callback bridge.
/// Kept retained across C callbacks and released only after libmpv teardown finishes, preventing UAF and deadlocks.
private final class SafeCallbackBox {
    private let lock = NSLock()
    private var handler: (() -> Void)?

    func set(_ cb: (() -> Void)?) {
        lock.lock()
        handler = cb
        lock.unlock()
    }

    func fire() {
        lock.lock()
        let cb = handler
        lock.unlock()
        cb?()
    }
}

/// Owns all mpvQueue-exclusive native resources so shutdown/deinit never races with background playback work (P0-01).
private final class MPVQueueResources {
    let ranges = RangeStreamRegistry()
    var startedPlayback = false
    var requestedPause = false
    var seekID: UInt64 = 0
    var pendingSeek: (id: UInt64, target: Double, exact: Bool, replay: Bool)?
    var seekAccepted = false
    var restartSeen = false
    var seekVerifyTimer: DispatchSourceTimer?
    var seekVerifyState: (id: UInt64, attempts: Int, stableTicks: Int, lastPosition: Double)?
    var cachePaused = false
    var mpv: OpaquePointer?
    var retainedWakeupBoxPtr: UnsafeMutableRawPointer?
    /// Keeps the CAMetalLayer and its NSView host (retained by MoltenVK's MVKBlockObserver via layer.delegate)
    /// alive until AFTER `mpv_terminate_destroy` completes, then releases both on the main thread.
    var retainedMetalLayer: LuminoMetalLayer?
    var retainedVideoHost: MPVMetalHostNSView?
    var enableHDRNativeOutput: Bool = true
    var currentDisplayEDR: Double = 1.0
    var maxPotentialDisplayEDR: Double = 1.0
    var appliedColorProfileKey: String = ""

    var sleepAssertionID: IOPMAssertionID = 0
    var isHoldingSleepAssertion: Bool = false

    var subPosAnimTimer: DispatchSourceTimer?
    var currentSubPos: Double = 100.0
    var targetSubPos: Double = 100.0

    var expectedEntry: Int64?
    var startedEntry: Int64?
    var activeSessionId: UInt64 = 0
    var isTransitioningSession: Bool = false
    var sessionHasLoadedFile: Bool = false
    var pendingExternalSubtitles: [ExternalSubtitleTrack] = []
    var pendingExternalSubsSessionId: UInt64 = 0
    var tempSubtitleFiles: [URL] = []
    var remoteSubtitles: [Int: ExternalSubtitleTrack] = [:]
    var requestedSubtitle: Int?
    var requestedSubtitleWasManual: Bool = false
    var subtitleTasks: [Task<Void, Never>] = []

    var lastAppliedShaderSize: CGSize = .zero
    var currentAnime4KMode: Anime4KMode = .off
    var autoSelectSubtitle: Bool = true
    var preferredSubtitleLang: SubtitleLanguagePreference = .simplifiedChinese
    var userManuallySelectedSub: Bool = false
    var bestAutoSubScore: Int = Int.min
    var fileLoadedWallTime: Date = .distantPast

    var lastKnownDuration: Double = 0
    var currentSpeed: Double = 1.0
    var lastTimePosPublishAt: CFTimeInterval = 0
    var lastPublishedTimePos: Double = -1
    var lastProgressCallbackAt: CFTimeInterval = 0
    var lastStatsPublishAt: CFTimeInterval = 0
    var statsPanelVisible: Bool = false
    var cachedStats: MPVPlaybackStats = MPVPlaybackStats()
    var lastErrorDetail: String? = nil

    func acquireSleepAssertion() {
        guard !isHoldingSleepAssertion else { return }
        let res = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Lumino Video Playback" as CFString,
            &sleepAssertionID
        )
        if res == kIOReturnSuccess {
            isHoldingSleepAssertion = true
        }
    }

    func releaseSleepAssertion() {
        guard isHoldingSleepAssertion else { return }
        IOPMAssertionRelease(sleepAssertionID)
        isHoldingSleepAssertion = false
    }

    func cancelSubPosTimer() {
        subPosAnimTimer?.cancel()
        subPosAnimTimer = nil
    }

    func cancelSeekVerify() {
        seekVerifyTimer?.cancel()
        seekVerifyTimer = nil
        seekVerifyState = nil
    }

    func cleanupTempSubtitles() {
        subtitleTasks.forEach { $0.cancel() }
        subtitleTasks.removeAll()
        requestedSubtitle = nil
        requestedSubtitleWasManual = false
        remoteSubtitles.removeAll()
        for url in tempSubtitleFiles {
            try? FileManager.default.removeItem(at: url)
        }
        tempSubtitleFiles.removeAll()
    }

    /// Must be invoked strictly on `mpvQueue`.
    /// Destroys libmpv (and its Vulkan/MoltenVK swapchain) BEFORE releasing the retained CAMetalLayer on the main thread.
    func teardownOnQueue() {
        ranges.reset()
        cancelSubPosTimer()
        cancelSeekVerify()
        releaseSleepAssertion()
        cleanupTempSubtitles()
        pendingExternalSubtitles = []

        let handle = mpv
        mpv = nil
        let wakeupPtr = retainedWakeupBoxPtr
        retainedWakeupBoxPtr = nil

        // Prevent MoltenVK teardown callbacks from dispatching synchronously to main thread.
        retainedMetalLayer?.invalidateForTeardown()

        if let handle {
            mpv_set_wakeup_callback(handle, nil, nil)
            mpv_terminate_destroy(handle)
        }
        if let wakeupPtr {
            Unmanaged<SafeCallbackBox>.fromOpaque(wakeupPtr).release()
        }
        let layerToRelease = retainedMetalLayer
        retainedMetalLayer = nil
        let hostToRelease = retainedVideoHost
        retainedVideoHost = nil
        if layerToRelease != nil || hostToRelease != nil {
            DispatchQueue.main.async {
                _ = layerToRelease
                _ = hostToRelease
            }
        }
    }
}

final class MPVController: ObservableObject {
    @Published var isPlaying: Bool = false
    @Published var isPaused: Bool = true
    @Published private(set) var pendingPosition: Double?
    @Published private(set) var timelineID: UInt64 = 0
    @Published private(set) var loadingStage = "正在准备播放…"
    @Published var isBuffering: Bool = false
    @Published var bufferingPercent: Int = 0
    @Published var timePos: Double = 0
    private(set) var timePosWallTime: CFTimeInterval = 0
    @Published var duration: Double = 0
    @Published var volume: Double = 100
    @Published var isMuted: Bool = false
    @Published var speed: Double = 1.0
    @Published var audioTracks: [MPVTrack] = []
    @Published var subtitleTracks: [MPVTrack] = []
    @Published var currentAudioId: Int = -1
    @Published var currentSubtitleId: Int = -1
    @Published var subtitleDelay: Double = 0
    @Published var aspectMode: VideoAspectMode = .auto
    @Published var anime4KMode: Anime4KMode = .off
    @Published var stats: MPVPlaybackStats = MPVPlaybackStats()
    @Published var errorMessage: String?
    @Published var errorDetail: String?
    @Published private(set) var isSeekable = false
    @Published var hasLoadedFile: Bool = false
    @Published var isAtEOF: Bool = false
    var fileUnloadedAtEOF: Bool { isAtEOF && !hasLoadedFile }

    // Session-attributed callbacks (P1-03, P1-04)
    var onFileLoaded: ((UInt64) -> Void)?
    var onSubtitleFailure: (() -> Void)?
    var onPlaybackRestart: ((UInt64, Double) -> Void)?
    var onEOFReached: ((UInt64) -> Void)?
    var onPlaybackError: ((UInt64, String, String?) -> Void)?
    var onProgressTick: ((UInt64, Double, Double) -> Void)?

    private let resources = MPVQueueResources()
    private let mpvQueue = DispatchQueue(label: "com.lumino.mpv.queue", qos: .userInitiated)
    private let stateLock = NSLock()
    private var isShuttingDown = false
    private var engineInitFailed = false
    private var monitor: DispatchSourceTimer?
    private var lastAdvance = 0.0
    private var lastSample = -1.0
    private var waitSince = 0.0
    private var seekGeneration: UInt64 = 0
    private(set) var failedTarget: Double?
    var retryPosition: Double { failedTarget ?? pendingPosition ?? timePos }
    #if LUMINO_CHECKS
    private(set) var verifiedSeekCount = 0
    // Exercise the real command/restart/timer path when the decoder snaps to a keyframe.
    var testSeekLanding: Double?
    #endif
    private(set) var usingRanges = false
    private(set) var pauseIntent = false
    @MainActor weak var videoHost: MPVMetalHostNSView?
    private var resizeQueued = false // guarded by stateLock
    private var hasAttachedMetalLayer = false
    private weak var attachedMetalLayer: LuminoMetalLayer?
    private var isRenderContextReady = false
    private var pendingLoadWork: (() -> Void)?
    private var desiredPause = false // guarded by stateLock, including pre-attachment input
    private var nextSessionCounter: UInt64 = 0
    private var latestRequestedSessionId: UInt64 = 0
    private var latestCacheSpeedKBpsValue: Double = 0

    var latestCacheSpeedKBps: Double {
        stateLock.withLock { latestCacheSpeedKBpsValue }
    }

    init() {
        setlocale(LC_NUMERIC, "C")
        // Silence harmless MoltenVK info/warn messages while keeping genuine errors visible.
        setenv("MVK_CONFIG_LOG_LEVEL", "1", 0)
        #if LUMINO_CHECKS
        initializeMPV(metalLayer: nil, enableHDRNativeOutput: false)
        #endif
    }

    deinit {
        shutdown()
    }

    // MARK: - Unified Metal / Vulkan (gpu-next + libplacebo + MoltenVK) Surface Attachment

    func attachMetalLayer(
        _ layer: LuminoMetalLayer,
        hostView: MPVMetalHostNSView? = nil,
        enableHDRNativeOutput: Bool,
        currentDisplayEDR: Double = 1.0,
        maxPotentialDisplayEDR: Double = 1.0
    ) {
        let shouldAttach: Bool = stateLock.withLock {
            if isShuttingDown || hasAttachedMetalLayer {
                return false
            }
            hasAttachedMetalLayer = true
            attachedMetalLayer = layer
            return true
        }
        guard shouldAttach else {
            if let hostView {
                DispatchQueue.main.async { _ = hostView }
            }
            return
        }

        let safeCurEDR = max(1.0, currentDisplayEDR)
        let safePotEDR = max(safeCurEDR, maxPotentialDisplayEDR)
        mpvQueue.async { [weak self] in
            guard let self, !self.checkShuttingDown() else {
                if let hostView {
                    DispatchQueue.main.async { _ = hostView }
                }
                return
            }
            self.resources.enableHDRNativeOutput = enableHDRNativeOutput
            self.resources.currentDisplayEDR = safeCurEDR
            self.resources.maxPotentialDisplayEDR = safePotEDR
            self.initializeMPV(metalLayer: layer, hostView: hostView, enableHDRNativeOutput: enableHDRNativeOutput)
        }
    }

    #if LUMINO_RENDER_CHECKS
    func unloadOnNextEOFForTesting() {
        mpvQueue.async { self.setProperty("keep-open", "no") }
    }

    func outputPixelSize() async -> CGSize {
        await withCheckedContinuation { readOutputSize($0) }
    }

    private func readOutputSize(_ response: CheckedContinuation<CGSize, Never>) {
        mpvQueue.async {
            // The test videos are 16:9. Verify the actual video rectangle as
            // well as the swapchain size, including asymmetric rounding by 1px.
            struct Output: Decodable { let w, h, ml, mr, mt, mb: Int }
            guard let json = self.getString("osd-dimensions"),
                  let d = try? JSONDecoder().decode(Output.self, from: Data(json.utf8)),
                  abs(d.ml - d.mr) <= 1, abs(d.mt - d.mb) <= 1, min(d.ml, d.mt) == 0,
                  abs((d.w - d.ml - d.mr) * 9 - (d.h - d.mt - d.mb) * 16) <= 16 else {
                response.resume(returning: .zero)
                return
            }
            response.resume(returning: CGSize(width: d.w, height: d.h))
        }
    }
    private(set) var observedSeekCount = 0
    #endif

    // The embedded MoltenVK adapter handles window-scale as a request to read
    // the latest drawableSize on the VO thread. Coalesce live-resize bursts.
    func requestVideoResize() {
        let enqueue = stateLock.withLock {
            guard !isShuttingDown, !resizeQueued else { return false }
            resizeQueued = true
            return true
        }
        guard enqueue else { return }
        mpvQueue.asyncAfter(deadline: .now() + .milliseconds(32)) { [weak self] in
            guard let self else { return }
            self.stateLock.withLock { self.resizeQueued = false }
            guard self.resources.sessionHasLoadedFile, self.isLatestSession(self.resources.activeSessionId),
                  self.resources.retainedMetalLayer != nil else { return }
            self.setProperty("window-scale", "1")
        }
    }

    /// Updates live macOS screen EDR headroom (e.g. when pressing brightness keys or moving between displays).
    /// Immediately adjusts `target-peak` for active HDR/Dolby Vision playback without recreating the swapchain.
    func updateDisplayEDR(current: Double, maxPotential: Double) {
        let safeCur = max(1.0, current)
        let safePot = max(safeCur, maxPotential)
        mpvQueue.async { [weak self] in
            guard let self, !self.checkShuttingDown(), self.resources.mpv != nil else { return }
            let curChanged = abs(self.resources.currentDisplayEDR - safeCur) >= 0.03
            let potChanged = abs(self.resources.maxPotentialDisplayEDR - safePot) >= 0.03
            guard curChanged || potChanged else { return }
            self.resources.currentDisplayEDR = safeCur
            self.resources.maxPotentialDisplayEDR = safePot
            if self.resources.sessionHasLoadedFile {
                self.applyColorPipelineIfNeeded(sessionId: self.resources.activeSessionId)
            }
        }
    }

    private func initializeMPV(metalLayer: LuminoMetalLayer?, hostView: MPVMetalHostNSView? = nil, enableHDRNativeOutput: Bool) {
        guard !checkShuttingDown(), resources.mpv == nil else {
            if let hostView { DispatchQueue.main.async { _ = hostView } }
            return
        }

        guard let handle = mpv_create() else {
            if let hostView { DispatchQueue.main.async { _ = hostView } }
            initializationFailed("无法初始化 libmpv 播放引擎")
            return
        }
        resources.mpv = handle

        if let metalLayer {
            resources.retainedMetalLayer = metalLayer
            resources.retainedVideoHost = hostView
            var widPtr = Int64(Int(bitPattern: Unmanaged.passUnretained(metalLayer).toOpaque()))
            mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &widPtr)
            setOption(handle, "vo", "gpu-next")
            setOption(handle, "gpu-api", "vulkan")
            setOption(handle, "gpu-context", "moltenvk")
            // `target-colorspace-hint` must be configured prior to mpv_initialize.
            // With "yes", SDR content uses an SDR swapchain (BT.709/sRGB) while HDR10/HLG/Dolby Vision
            // automatically switches the Metal layer to wide-gamut EDR output; "no" forces SDR tone-mapping.
            setOption(handle, "target-colorspace-hint", enableHDRNativeOutput ? "yes" : "no")
            #if !LUMINO_RENDER_CHECKS
            // Persist compiled libplacebo / Anime4K / CAS Metal shader cache so repeat launches stay instant.
            if let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
                let shaderCacheDir = cachesDir.appendingPathComponent("Lumino/shaders", isDirectory: true)
                try? FileManager.default.createDirectory(at: shaderCacheDir, withIntermediateDirectories: true)
                setOption(handle, "gpu-shader-cache", "yes")
                setOption(handle, "gpu-shader-cache-dir", shaderCacheDir.path)
            }
            #endif
        } else {
            setOption(handle, "vo", "null")
            setOption(handle, "ao", "null")
        }

        setOption(handle, "hwdec", "auto-safe")
        setOption(handle, "gpu-hwdec-interop", "auto")
        setOption(handle, "keep-open", "yes")
        setOption(handle, "osd-level", "0")
        setOption(handle, "sub-auto", "fuzzy")
        setOption(handle, "sub-font", "PingFang SC")
        setOption(handle, "sub-font-size", "46")
        setOption(handle, "sub-border-size", "2.4")
        setOption(handle, "sub-shadow-offset", "1.2")
        // "scale" preserves ASS styling & positioned signs while allowing sub-pos HUD avoidance
        setOption(handle, "sub-ass-override", "scale")
        resources.currentSubPos = resources.targetSubPos
        setOption(handle, "sub-pos", String(format: "%.1f", resources.targetSubPos))
        setOption(handle, "cache", "yes")
        setOption(handle, "cache-secs", "45")
        setOption(handle, "demuxer-max-bytes", "150MiB")
        setOption(handle, "demuxer-max-back-bytes", "60MiB")
        setOption(handle, "audio-channels", "auto")
        setOption(handle, "volume-max", "150")
        setOption(handle, "hr-seek", "yes")
        setOption(handle, "hr-seek-framedrop", "yes")
        // Secure default: enforce TLS certificate verification unless explicitly authorized for a self-signed Emby origin (P0-04)
        setOption(handle, "tls-verify", "yes")
        setOption(handle, "network-timeout", "10")
        setOption(handle, "user-agent", "Lumino/1.0 (macOS)")
        mpv_request_log_messages(handle, "warn")

        let status = mpv_initialize(handle)
        if status < 0 {
            resources.mpv = nil
            mpv_terminate_destroy(handle)
            let layerToRelease = resources.retainedMetalLayer
            resources.retainedMetalLayer = nil
            let hostToRelease = resources.retainedVideoHost
            resources.retainedVideoHost = nil
            if layerToRelease != nil || hostToRelease != nil {
                DispatchQueue.main.async {
                    _ = layerToRelease
                    _ = hostToRelease
                }
            }
            let msg = String(cString: mpv_error_string(status))
            PlaybackLogger.shared.record(level: "ERROR", category: "mpv", message: "mpv_initialize failed: \(msg)")
            initializationFailed("Metal 渲染引擎初始化失败：\(msg)")
            return
        }

        resources.ranges.register(handle)
        mpv_observe_property(handle, 1, "time-pos", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 2, "duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 3, "pause", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 4, "paused-for-cache", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 5, "cache-buffering-state", MPV_FORMAT_INT64)
        mpv_observe_property(handle, 6, "volume", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 7, "mute", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 8, "speed", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 9, "eof-reached", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 10, "track-list", MPV_FORMAT_NODE)
        mpv_observe_property(handle, 11, "video-params/w", MPV_FORMAT_INT64)
        mpv_observe_property(handle, 12, "video-params/h", MPV_FORMAT_INT64)
        mpv_observe_property(handle, 13, "video-codec", MPV_FORMAT_STRING)
        mpv_observe_property(handle, 14, "audio-codec-name", MPV_FORMAT_STRING)
        mpv_observe_property(handle, 15, "hwdec-current", MPV_FORMAT_STRING)
        mpv_observe_property(handle, 16, "estimated-vf-fps", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 17, "frame-drop-count", MPV_FORMAT_INT64)
        mpv_observe_property(handle, 18, "cache-speed", MPV_FORMAT_INT64)
        mpv_observe_property(handle, 19, "video-bitrate", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 20, "sub-delay", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 21, "current-vo", MPV_FORMAT_STRING)
        mpv_observe_property(handle, 22, "video-params/gamma", MPV_FORMAT_STRING)
        mpv_observe_property(handle, 23, "video-params/colormatrix", MPV_FORMAT_STRING)
        mpv_observe_property(handle, 24, "seekable", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 25, "seeking", MPV_FORMAT_FLAG)

        // Retain wakeup callback box until mpv_terminate_destroy finishes (prevents UAF on exit)
        let wakeupBox = SafeCallbackBox()
        wakeupBox.set { [weak self] in
            self?.drainEvents()
        }
        let retainedPtr = Unmanaged.passRetained(wakeupBox).toOpaque()
        resources.retainedWakeupBoxPtr = retainedPtr

        mpv_set_wakeup_callback(handle, { ctx in
            guard let ctx else { return }
            let box = Unmanaged<SafeCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
            box.fire()
        }, retainedPtr)

        let pendingWork: (() -> Void)? = stateLock.withLock {
            if isShuttingDown { return nil }
            isRenderContextReady = true
            let pending = pendingLoadWork
            pendingLoadWork = nil
            return pending
        }
        pendingWork?()
    }

    // MARK: - Playback Controls

    @discardableResult
    func load(
        url: URL,
        externalAudioURL: URL? = nil,
        headers: [String: String] = [:],
        httpProxy: String? = nil,
        allowInsecureTLS: Bool = false,
        startPosition: Double = 0,
        hardwareDecoding: Bool = true,
        anime4KMode: Anime4KMode = .off,
        volume: Double = 100,
        speed: Double = 1.0,
        autoSelectSubtitle: Bool = true,
        preferredSubtitleLanguage: SubtitleLanguagePreference = .simplifiedChinese,
        subtitleFontName: String = "",
        subtitleFontSize: Double = 46,
        overrideASSSubtitleFont: Bool = false,
        externalSubtitles: [ExternalSubtitleTrack] = [],
        useRanges: Bool = false,
        seed: RangeStream.Seed? = nil,
        seedMatchKey: String? = nil,
        paused: Bool = false
    ) -> UInt64 {
        // Publish a complete new session before any worker can issue callbacks.
        dispatchPrecondition(condition: .onQueue(.main))
        let sessionId: UInt64 = stateLock.withLock {
            nextSessionCounter += 1
            latestRequestedSessionId = nextSessionCounter
            desiredPause = paused
            latestCacheSpeedKBpsValue = 0
            return nextSessionCounter
        }

        let useReader = useRanges && httpProxy == nil && headers.isEmpty && externalAudioURL == nil && RangeStream.eligible(url)
        resources.ranges.reset()
        let baseline = seekGeneration
        self.pauseIntent = paused
        self.usingRanges = useReader
        self.isPaused = paused
        self.isPlaying = false
        self.pendingPosition = nil
        self.failedTarget = nil
        self.bufferingPercent = 0
        self.timelineID &+= 1
        self.loadingStage = "正在打开媒体…"
        self.startMonitor(sessionId)
        self.errorMessage = nil
        self.errorDetail = nil
        self.isBuffering = true
        self.timePos = startPosition
        self.timePosWallTime = 0
        self.duration = 0
        self.hasLoadedFile = false
        self.isSeekable = false
        self.isAtEOF = false
        self.anime4KMode = anime4KMode
        self.volume = max(0, min(150, volume))
        self.speed = speed
        self.audioTracks = []
        self.subtitleTracks = []
        self.currentAudioId = -1
        self.currentSubtitleId = -1
        self.stats = MPVPlaybackStats()

        let work: () -> Void = { [weak self] in
            guard let self else { return }
            guard !self.checkShuttingDown(), self.resources.mpv != nil else { return }
            guard self.isLatestSession(sessionId) else { return }

            self.resources.ranges.reset()
            self.resources.cancelSeekVerify()
            self.resources.startedPlayback = false
            self.resources.seekID = baseline
            self.resources.restartSeen = false
            self.resources.pendingSeek = nil
            self.resources.requestedPause = self.stateLock.withLock { self.desiredPause }
            self.resources.cachePaused = false
            self.resources.expectedEntry = nil
            self.resources.startedEntry = nil
            self.resources.activeSessionId = sessionId
            self.resources.isTransitioningSession = true
            self.resources.sessionHasLoadedFile = false
            self.resources.releaseSleepAssertion()
            self.resources.cleanupTempSubtitles()
            self.resources.pendingExternalSubtitles = externalSubtitles
            self.resources.pendingExternalSubsSessionId = sessionId
            self.resources.lastAppliedShaderSize = .zero
            self.resources.currentAnime4KMode = anime4KMode
            self.resources.autoSelectSubtitle = autoSelectSubtitle
            self.resources.preferredSubtitleLang = preferredSubtitleLanguage
            self.resources.userManuallySelectedSub = false
            self.resources.bestAutoSubScore = Int.min
            self.resources.lastKnownDuration = 0
            self.resources.currentSpeed = max(0.1, min(8.0, speed))
            self.resources.lastTimePosPublishAt = 0
            self.resources.lastPublishedTimePos = -1
            self.resources.lastProgressCallbackAt = 0
            self.resources.cachedStats = MPVPlaybackStats()
            self.resources.lastErrorDetail = nil

            let targetSummary = PlaybackLogger.sanitizedURLSummary(url)
            let proxyLabel = httpProxy == nil ? "direct" : "enabled"
            PlaybackLogger.shared.record(
                level: "INFO",
                category: "mpv",
                message: "load session=\(sessionId) target=\(targetSummary) proxy=\(proxyLabel) ranges=\(useReader) externalAudio=\(externalAudioURL != nil) hwdec=\(hardwareDecoding)"
            )

            self.setProperty("hwdec", hardwareDecoding ? "auto-safe" : "no")
            self.setProperty("tls-verify", allowInsecureTLS ? "no" : "yes")
            self.setProperty("volume", volume)
            self.setProperty("speed", speed)
            self.setProperty("pause", self.resources.requestedPause)
            self.setProperty("slang", preferredSubtitleLanguage.mpvSlang)
            self.setProperty("sid", autoSelectSubtitle ? "auto" : "no")
            self.applySubtitleStyleInternal(
                fontName: subtitleFontName,
                fontSize: subtitleFontSize,
                overrideASS: overrideASSSubtitleFont
            )

            self.setHTTPHeaders(headers)
            self.setProperty("http-proxy", httpProxy ?? "")
            self.setExternalAudioURL(externalAudioURL)

            if startPosition > 0.05 {
                self.setProperty("start", String(format: "%.2f", startPosition))
            } else {
                self.setProperty("start", "none")
            }

            // Reset scalers and color pipeline before loading so an SDR video after HDR returns cleanly to SDR
            self.applyDefaultScalerInternal()
            self.setStringArrayProperty("glsl-shaders", [])
            self.resetColorPipelineToAutoInternal()

            var target = url.isFileURL ? url.path : url.absoluteString
            if useReader, let uri = self.resources.ranges.prepare(
                url: url,
                allowSelfSigned: allowInsecureTLS,
                seed: seed,
                matchKey: seedMatchKey,
                onFailure: { [weak self] reason in
                    DispatchQueue.main.async {
                        self?.fail(sessionId, message: "媒体分段读取失败", detail: reason)
                    }
                }
            ) {
                target = uri
            }
            self.loadEntry(target, sessionId: sessionId)
        }

        let ready: Bool = stateLock.withLock {
            if isShuttingDown { return false }
            if isRenderContextReady {
                return true
            } else {
                pendingLoadWork = work
                return false
            }
        }

        if ready {
            mpvQueue.async(execute: work)
        } else {
            mpvQueue.async { [weak self] in
                guard let self, self.engineInitFailed,
                      let layer = self.stateLock.withLock({
                          self.latestRequestedSessionId == sessionId && self.pendingLoadWork != nil ? self.attachedMetalLayer : nil
                      }) else { return }
                self.engineInitFailed = false
                self.initializeMPV(metalLayer: layer, enableHDRNativeOutput: self.resources.enableHDRNativeOutput)
            }
        }
        return sessionId
    }

    private func initializationFailed(_ message: String) {
        engineInitFailed = true
        let sid = stateLock.withLock { () -> UInt64 in
            pendingLoadWork = nil
            return latestRequestedSessionId
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isLatestSession(sid) else { return }
            self.usingRanges = false
            self.fail(sid, message: message)
        }
    }

    // Main-queue watchdog independent of the native command queue and proxy policy.
    private func startMonitor(_ sid: UInt64) {
        monitor?.cancel()
        waitSince = CACurrentMediaTime()
        lastAdvance = waitSince
        lastSample = -1
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(150))
        timer.setEventHandler { [weak self] in
            guard let self, self.isLatestSession(sid) else { return }
            self.checkProgress(sid, now: CACurrentMediaTime())
        }
        monitor = timer
        timer.resume()
    }

    private func checkProgress(_ sid: UInt64, now: Double) {
        if isAtEOF {
            monitor?.schedule(deadline: .distantFuture)
            return
        }
        if !hasLoadedFile || pendingPosition != nil {
            let positioning = pendingPosition != nil
            if now - waitSince >= (positioning ? 14 : 20) {
                fail(sid, message: positioning ? "定位超时，请重试" : "打开媒体超时，请重试")
            }
            return
        }
        if isPaused {
            lastAdvance = now
            monitor?.schedule(deadline: .distantFuture)
            return
        }
        if timePos != lastSample {
            lastSample = timePos
            lastAdvance = now
            return
        }
        if now - lastAdvance > 14 {
            fail(sid, message: "媒体读取超时，请重试")
        } else if now - lastAdvance > 2 && !isBuffering {
            loadingStage = "正在等待媒体数据…"
            bufferingPercent = 0
            isBuffering = true
        }
    }

    private func fail(_ sid: UInt64, message: String, detail: String? = nil) {
        guard isLatestSession(sid) else { return }
        let started = hasLoadedFile
        failedTarget = pendingPosition
        pendingPosition = nil
        isPlaying = false
        isBuffering = false
        hasLoadedFile = false
        errorMessage = message
        errorDetail = detail
        monitor?.cancel()
        PlaybackLogger.shared.record(level: "error", category: "playback",
            message: "session=\(sid) started=\(started) seek=\(failedTarget != nil) \(message) \(detail ?? "")")
        stateLock.withLock {
            latestRequestedSessionId = UInt64.max
            pendingLoadWork = nil
        }
        stop()
        onPlaybackError?(sid, message, detail)
    }

    static func isNaturalEnd(position: Double, duration: Double, live: Bool) -> Bool {
        guard !live, duration.isFinite, duration > 0, position.isFinite else { return false }
        let tolerance = min(5, max(0.5, duration * 0.02))
        return position >= duration - tolerance
    }

    func reportInterruption(_ sid: UInt64) {
        fail(sid, message: "媒体提前结束，已保留实际播放进度")
    }

    func setStatsPanelVisible(_ visible: Bool) {
        mpvQueue.async { [weak self] in
            guard let self, !self.checkShuttingDown() else { return }
            self.resources.statsPanelVisible = visible
            if visible {
                let snap = self.resources.cachedStats
                DispatchQueue.main.async {
                    self.stats = snap
                }
            }
        }
    }

    func togglePlayPause() {
        if isAtEOF {
            seek(to: 0, replay: true)
        } else {
            setPaused(!pauseIntent)
        }
    }

    func setPaused(_ paused: Bool) {
        guard errorMessage == nil else { return }
        pauseIntent = paused
        if !paused { resumeMonitor() }
        isPaused = paused
        let sid = stateLock.withLock {
            desiredPause = paused
            return latestRequestedSessionId
        }
        mpvQueue.async { [weak self] in
            guard let self, self.isLatestSession(sid) else { return }
            self.resources.requestedPause = paused
            self.setProperty("pause", paused)
        }
    }

    private func resumeMonitor() {
        lastAdvance = CACurrentMediaTime()
        monitor?.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(150))
    }

    func seek(to seconds: Double, exact: Bool = true, replay: Bool = false) {
        guard hasLoadedFile, seconds.isFinite, errorMessage == nil else { return }
        if replay {
            // Unpausing before the seek lets keep-open pause the old last frame again.
            pauseIntent = false
            stateLock.withLock { desiredPause = false }
        }
        let target = max(0, duration > 0 ? min(seconds, max(0, duration - 0.05)) : seconds)
        let sid = stateLock.withLock { latestRequestedSessionId }
        seekGeneration &+= 1
        let generation = seekGeneration
        resumeMonitor()
        pendingPosition = target
        isAtEOF = false
        isBuffering = true
        bufferingPercent = 0
        loadingStage = "正在定位…"
        waitSince = CACurrentMediaTime()
        #if LUMINO_CHECKS
        let commandTarget = testSeekLanding ?? target
        #else
        let commandTarget = target
        #endif
        // Coalesce repeated keys without publishing a speculative time-pos to history.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.065) { [weak self] in
            guard let self, self.seekGeneration == generation, self.isLatestSession(sid) else { return }
            self.mpvQueue.async { [weak self] in
                guard let self, self.isLatestSession(sid) else { return }
                guard self.resources.sessionHasLoadedFile else {
                    self.rejectSeek(sid, generation)
                    return
                }
                self.resources.cancelSeekVerify()
                self.resources.seekID = generation
                self.resources.pendingSeek = (generation, target, exact, replay)
                self.resources.seekAccepted = false
                self.resources.restartSeen = false
                self.resources.releaseSleepAssertion()
                let mode = exact ? "absolute+exact" : "absolute+keyframes"
                let status = self.command(["seek", String(format: "%.3f", commandTarget), mode], id: generation)
                if status < 0 { self.rejectSeek(sid, generation) }
            }
        }
    }

    func seekRelative(_ delta: Double) {
        seek(to: (pendingPosition ?? timePos) + delta)
    }

    private func rejectSeek(_ sid: UInt64, _ generation: UInt64) {
        resources.cancelSeekVerify()
        resources.pendingSeek = nil
        DispatchQueue.main.async {
            guard self.seekGeneration == generation else { return }
            self.fail(sid, message: "当前媒体无法定位，请重新加载")
        }
    }

    func setVolume(_ value: Double) {
        let clamped = max(0, min(150, value))
        volume = clamped
        if clamped > 0 { isMuted = false }
        mpvQueue.async { [weak self] in
            self?.setProperty("volume", clamped)
            if clamped > 0 {
                self?.setProperty("mute", false)
            }
        }
    }

    func toggleMute() {
        let next = !isMuted
        isMuted = next
        mpvQueue.async { [weak self] in
            self?.setProperty("mute", next)
        }
    }

    func setSpeed(_ value: Double) {
        let clamped = max(0.25, min(4.0, value))
        mpvQueue.async { [weak self] in
            self?.setProperty("speed", clamped)
        }
    }

    func selectAudioTrack(_ id: Int) {
        mpvQueue.async { [weak self] in
            self?.setProperty("aid", "\(id)")
        }
    }

    func selectSubtitleTrack(_ id: Int?) {
        mpvQueue.async { [weak self] in
            guard let self else { return }
            self.resources.userManuallySelectedSub = true
            self.resources.subtitleTasks.forEach { $0.cancel() }
            self.resources.requestedSubtitle = nil
            self.resources.requestedSubtitleWasManual = false
            if let id, let sub = self.resources.remoteSubtitles[id] {
                self.fetchRemoteSubtitle(id, sub, sessionId: self.resources.activeSessionId, manual: true)
            } else if let id {
                self.setProperty("sid", "\(id)")
            } else {
                self.setProperty("sid", "no")
            }
        }
    }

    /// Smoothly lifts subtitles above the floating bottom control capsule when HUD is visible,
    /// using an ultra-lightweight self-cancelling ease-out cubic timer strictly owned by mpvQueue (~0 CPU when idle).
    func setSubtitleLifted(_ lifted: Bool, animated: Bool = true) {
        let target: Double = lifted ? 84.5 : 100.0
        mpvQueue.async { [weak self] in
            guard let self, !self.checkShuttingDown() else { return }
            guard abs(self.resources.targetSubPos - target) > 0.05 else { return }
            self.resources.targetSubPos = target

            self.resources.cancelSubPosTimer()

            let startVal = self.resources.currentSubPos
            if !animated || abs(target - startVal) < 0.2 {
                self.resources.currentSubPos = target
                self.setPropertyAsync("sub-pos", target)
                return
            }

            let duration: Double = lifted ? 0.24 : 0.30
            let startTime = CACurrentMediaTime()
            let timer = DispatchSource.makeTimerSource(queue: self.mpvQueue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(16), leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in
                guard let self, !self.checkShuttingDown() else {
                    timer.cancel()
                    return
                }
                let elapsed = CACurrentMediaTime() - startTime
                let rawT = min(1.0, max(0.0, elapsed / duration))
                let eased = 1.0 - pow(1.0 - rawT, 3.0)
                let val = startVal + (target - startVal) * eased
                self.resources.currentSubPos = val
                self.setPropertyAsync("sub-pos", val)

                if rawT >= 1.0 {
                    self.resources.cancelSubPosTimer()
                }
            }
            self.resources.subPosAnimTimer = timer
            timer.resume()
        }
    }

    func addExternalSubtitle(url: URL, title: String? = nil) {
        mpvQueue.async { [weak self] in
            guard let self else { return }
            self.resources.userManuallySelectedSub = true
            self.resources.requestedSubtitle = nil
            let path = url.isFileURL ? url.path : url.absoluteString
            if let title, !title.isEmpty {
                self.command(["sub-add", path, "select", title])
            } else {
                self.command(["sub-add", path, "select"])
            }
        }
    }

    func setSubtitleDelay(_ delay: Double) {
        mpvQueue.async { [weak self] in
            self?.setProperty("sub-delay", delay)
        }
    }

    func applySubtitleStyle(fontName: String, fontSize: Double, overrideASS: Bool) {
        mpvQueue.async { [weak self] in
            self?.applySubtitleStyleInternal(fontName: fontName, fontSize: fontSize, overrideASS: overrideASS)
        }
    }

    private func applySubtitleStyleInternal(fontName: String, fontSize: Double, overrideASS: Bool) {
        let resolvedFont = fontName.trimmingCharacters(in: .whitespacesAndNewlines)
        setProperty("sub-font", resolvedFont.isEmpty ? "PingFang SC" : resolvedFont)
        setProperty("sub-font-size", max(20, min(84, fontSize)))
        setProperty("sub-ass-override", overrideASS ? "force" : "scale")
    }

    func setAspectMode(_ mode: VideoAspectMode) {
        DispatchQueue.main.async {
            self.aspectMode = mode
        }
        mpvQueue.async { [weak self] in
            switch mode {
            case .auto:
                self?.setProperty("panscan", 0.0)
                self?.setProperty("video-aspect-override", "-1")
            case .fill:
                self?.setProperty("video-aspect-override", "-1")
                self?.setProperty("panscan", 1.0)
            default:
                self?.setProperty("panscan", 0.0)
                self?.setProperty("video-aspect-override", mode.rawValue)
            }
        }
    }

    func setHardwareDecoding(_ enabled: Bool) {
        mpvQueue.async { [weak self] in
            self?.setProperty("hwdec", enabled ? "auto-safe" : "no")
        }
    }

    func setAnime4KMode(_ mode: Anime4KMode) {
        DispatchQueue.main.async {
            self.anime4KMode = mode
        }
        mpvQueue.async { [weak self] in
            guard let self else { return }
            self.resources.currentAnime4KMode = mode
            self.applyAnime4KInternal(mode: mode)
        }
    }

    func stop() {
        resources.ranges.reset()
        monitor?.cancel()
        mpvQueue.async { [weak self] in
            guard let self else { return }
            self.resources.ranges.reset()
            self.resources.cleanupTempSubtitles()
            self.resources.isTransitioningSession = true
            self.resources.sessionHasLoadedFile = false
            self.resources.cancelSubPosTimer()
            self.resources.cancelSeekVerify()
            self.resources.startedEntry = nil
            self.resources.expectedEntry = nil
            self.command(["stop"])
            self.resources.releaseSleepAssertion()
        }
    }

    /// Thread-safe, deadlock-free shutdown:
    /// 1. Marks shutdown & disconnects UI callbacks immediately.
    /// 2. Silences the wakeup callback before teardown.
    /// 3. Terminates libmpv (including Vulkan/MoltenVK swapchain) on `mpvQueue` using an independent
    ///    resources object (safe even from `deinit`), then releases the retained CAMetalLayer on Main Thread.
    func shutdown() {
        let (shouldProceed, layerToInvalidate): (Bool, LuminoMetalLayer?) = stateLock.withLock {
            if isShuttingDown { return (false, nil) }
            isShuttingDown = true
            isRenderContextReady = false
            pendingLoadWork = nil
            let layer = attachedMetalLayer
            attachedMetalLayer = nil
            return (true, layer)
        }
        guard shouldProceed else { return }
        resources.ranges.reset()
        monitor?.cancel()
        layerToInvalidate?.invalidateForTeardown()

        onFileLoaded = nil
        onProgressTick = nil
        onSubtitleFailure = nil
        onPlaybackRestart = nil
        onEOFReached = nil
        onPlaybackError = nil

        // Capture independent resource box (NEVER capture `self` in async cleanup, making deinit completely safe)
        let qResources = resources
        let queue = mpvQueue

        queue.async {
            if let wakeupPtr = qResources.retainedWakeupBoxPtr {
                let box = Unmanaged<SafeCallbackBox>.fromOpaque(wakeupPtr).takeUnretainedValue()
                box.set(nil)
            }
            qResources.teardownOnQueue()
        }
    }

    // MARK: - Private helpers

    private func checkShuttingDown() -> Bool {
        stateLock.withLock { isShuttingDown }
    }

    private func isLatestSession(_ sessionId: UInt64) -> Bool {
        stateLock.withLock { !isShuttingDown && sessionId == latestRequestedSessionId }
    }

    private func setHTTPHeaders(_ headers: [String: String]) {
        guard let mpv = resources.mpv else { return }

        var userAgent = "Lumino/1.0 (macOS)"
        var referrer = ""
        var extraHeaders: [(String, String)] = []

        for (key, value) in headers {
            switch key.lowercased() {
            case "user-agent":
                if !value.isEmpty { userAgent = value }
            case "referer", "referrer":
                referrer = value
            default:
                extraHeaders.append((key, value))
            }
        }

        mpv_set_property_string(mpv, "user-agent", userAgent)
        mpv_set_property_string(mpv, "referrer", referrer)

        if extraHeaders.isEmpty {
            // Clear string-list option via empty MPV_FORMAT_NODE_ARRAY instead of "" (avoids empty item)
            setStringArrayProperty("http-header-fields", [])
            return
        }
        let strings = extraHeaders.map { "\($0.0): \($0.1)" }
        setStringArrayProperty("http-header-fields", strings)
    }

    private func setExternalAudioURL(_ audioURL: URL?) {
        guard resources.mpv != nil else { return }
        guard let audioURL else {
            // Empty MPV_FORMAT_NODE_ARRAY clears audio-files cleanly without trying to open file ""
            setStringArrayProperty("audio-files", [])
            return
        }
        let target = audioURL.isFileURL ? audioURL.path : audioURL.absoluteString
        // Use MPV_FORMAT_NODE_ARRAY so ':' inside https:// URLs is never split as a path-list delimiter
        setStringArrayProperty("audio-files", [target])
    }

    private func setStringArrayProperty(_ name: String, _ values: [String]) {
        guard let mpv = resources.mpv else { return }
        let cStrings = values.map { strdup($0) }
        defer {
            for ptr in cStrings where ptr != nil { free(ptr) }
        }
        var nodes: [mpv_node] = cStrings.map { ptr in
            var node = mpv_node()
            node.format = MPV_FORMAT_STRING
            node.u.string = ptr
            return node
        }
        nodes.withUnsafeMutableBufferPointer { buf in
            var list = mpv_node_list(num: Int32(buf.count), values: buf.baseAddress, keys: nil)
            withUnsafeMutablePointer(to: &list) { listPtr in
                var root = mpv_node()
                root.format = MPV_FORMAT_NODE_ARRAY
                root.u.list = listPtr
                mpv_set_property(mpv, name, MPV_FORMAT_NODE, &root)
            }
        }
    }

    private func applyDefaultScalerInternal() {
        setProperty("scale", "spline36")
        setProperty("scale-blur", "0")
        setProperty("cscale", "bilinear")
        setProperty("dscale", "hermite")
        setProperty("deband", "no")
    }

    private func resetColorPipelineToAutoInternal() {
        guard resources.appliedColorProfileKey != "sdr-auto" else { return }
        resources.appliedColorProfileKey = "sdr-auto"
        setProperty("target-prim", "auto")
        setProperty("target-trc", "auto")
        setProperty("target-peak", "auto")
        setProperty("hdr-compute-peak", "auto")
        setProperty("tone-mapping", "auto")
        setProperty("gamut-mapping-mode", "auto")
    }

    /// Configures libplacebo's output space dynamically per video & display EDR headroom:
    /// - SDR video: keeps `auto` (10-bit BT.709/sRGB, wantsEDR=false, zero overhead).
    /// - HDR10 / HLG / Dolby Vision on an EDR-capable display with HDR native output enabled:
    ///   targets Display P3 Extended Linear (`RGBA16Float`, `kCGColorSpaceExtendedLinearDisplayP3`,
    ///   `wantsEDR=true`, `edrMetadata=nil`) with `target-peak = round(203 * curEDR)` and `bt.2390`
    ///   dynamic tone-mapping (`hdr-compute-peak=yes`). This feeds macOS EDR directly in `[0..curEDR]`,
    ///   preserving vibrant P3 saturation and unlocking true display brightness boost without MoltenVK's
    ///   static 10,000-nit CAEDRMetadata crushing.
    /// - HDR video with HDR native output disabled (or on a 1.0x SDR display):
    ///   uses `bt.2390` + `hdr-compute-peak=yes` dynamic tone-mapping into 203-nit SDR.
    private func applyColorPipelineIfNeeded(sessionId: UInt64) {
        guard resources.mpv != nil, !checkShuttingDown(), isLatestSession(sessionId) else { return }
        let isHDR = resources.cachedStats.isHDRContent
        let newOutputLabel: String
        let key: String

        if isHDR {
            if resources.enableHDRNativeOutput && resources.maxPotentialDisplayEDR > 1.01 {
                let effEDR = max(1.0, resources.currentDisplayEDR)
                let peakNits = max(203, Int(round(203.0 * effEDR)))
                key = "hdr-edr-p3-\(peakNits)"
                newOutputLabel = String(format: "Display P3 线性 EDR (%.1f× · %d nits)", effEDR, peakNits)
                if resources.appliedColorProfileKey != key {
                    let wasAlreadyLinearEDR = resources.appliedColorProfileKey.hasPrefix("hdr-edr-p3-")
                    resources.appliedColorProfileKey = key
                    if !wasAlreadyLinearEDR {
                        setProperty("target-prim", "display-p3")
                        setProperty("target-trc", "linear")
                        setProperty("hdr-compute-peak", "yes")
                        setProperty("tone-mapping", "bt.2390")
                        setProperty("gamut-mapping-mode", "perceptual")
                    }
                    setProperty("target-peak", "\(peakNits)")
                    PlaybackLogger.shared.record(
                        level: "INFO",
                        category: "hdr",
                        message: "EDR active session=\(sessionId) range=\(resources.cachedStats.dynamicRangeLabel) edr=\(String(format: "%.2f", effEDR))x peak=\(peakNits)nits"
                    )
                }
            } else {
                key = "hdr-sdr-tm"
                newOutputLabel = "HDR → SDR 动态映射 (BT.2390)"
                if resources.appliedColorProfileKey != key {
                    resources.appliedColorProfileKey = key
                    setProperty("target-prim", "bt.709")
                    setProperty("target-trc", "bt.1886")
                    setProperty("target-peak", "203")
                    setProperty("hdr-compute-peak", "yes")
                    setProperty("tone-mapping", "bt.2390")
                    setProperty("gamut-mapping-mode", "perceptual")
                }
            }
        } else {
            key = "sdr-auto"
            newOutputLabel = "标准 SDR 原色"
            resetColorPipelineToAutoInternal()
        }

        if resources.cachedStats.colorOutputMode != newOutputLabel {
            resources.cachedStats.colorOutputMode = newOutputLabel
            publishStatsIfNeeded(force: true, sessionId: sessionId)
        }
    }

    private func applyAnime4KInternal(mode: Anime4KMode, sizeChanged: Bool = false) {
        let width = Int(getInt64("video-params/w") ?? 0)
        let height = Int(getInt64("video-params/h") ?? 0)
        let size = CGSize(width: width, height: height)
        if sizeChanged && (size == resources.lastAppliedShaderSize || height <= 0) { return }
        resources.lastAppliedShaderSize = size
        if mode == .realVideo {
            // Live-action clarity profile: high-precision Jinc/EWA Lanczos + crisp chroma + light deband
            setProperty("scale", "ewa_lanczos")
            setProperty("scale-blur", "0.981251")
            setProperty("cscale", "spline36")
            setProperty("dscale", "mitchell")
            setProperty("deband", "yes")
            setProperty("deband-iterations", "1")
            setProperty("deband-threshold", "32")
            setProperty("deband-range", "16")
            setProperty("deband-grain", "16")
        } else {
            applyDefaultScalerInternal()
        }

        let paths = Anime4KManager.shaderChain(mode: mode, videoWidth: width, videoHeight: height)
        setStringArrayProperty("glsl-shaders", paths)
    }

    private func setOption(_ handle: OpaquePointer, _ name: String, _ value: String) {
        mpv_set_option_string(handle, name, value)
    }

    private func setProperty(_ name: String, _ value: String) {
        guard let mpv = resources.mpv, !checkShuttingDown() else { return }
        mpv_set_property_string(mpv, name, value)
    }

    private func setProperty(_ name: String, _ value: Double) {
        guard let mpv = resources.mpv, !checkShuttingDown() else { return }
        var v = value
        mpv_set_property(mpv, name, MPV_FORMAT_DOUBLE, &v)
    }

    private func setPropertyAsync(_ name: String, _ value: Double) {
        guard let mpv = resources.mpv, !checkShuttingDown() else { return }
        var v = value
        mpv_set_property_async(mpv, 0, name, MPV_FORMAT_DOUBLE, &v)
    }

    private func setProperty(_ name: String, _ value: Bool) {
        guard let mpv = resources.mpv, !checkShuttingDown() else { return }
        var v: CInt = value ? 1 : 0
        mpv_set_property(mpv, name, MPV_FORMAT_FLAG, &v)
    }

    // mpv_command_ret acknowledges playlist insertion, not network/file loading.
    // Called on mpvQueue so no event can be drained before we know the entry ID.
    private func loadEntry(_ target: String, sessionId: UInt64) {
        guard let mpv = resources.mpv, isLatestSession(sessionId), !checkShuttingDown() else { return }
        var result = mpv_node()
        let status = target.withCString { path in
            "loadfile".withCString { name in
                "replace".withCString { mode in
                    var args: [UnsafePointer<CChar>?] = [name, path, mode, nil]
                    return mpv_command_ret(mpv, &args, &result)
                }
            }
        }
        defer { mpv_free_node_contents(&result) }
        if status >= 0, result.format == MPV_FORMAT_NODE_MAP, let map = result.u.list?.pointee,
           let keys = map.keys, let values = map.values {
            for i in 0..<Int(map.num) {
                if let key = keys[i], String(cString: key) == "playlist_entry_id", values[i].format == MPV_FORMAT_INT64 {
                    resources.expectedEntry = values[i].u.int64
                    return
                }
            }
        }
        let reason = status < 0 ? String(cString: mpv_error_string(status)) : "libmpv 未返回播放条目标识"
        let detail = resources.lastErrorDetail
        PlaybackLogger.shared.record(level: "ERROR", category: "mpv", message: "loadEntry failed session=\(sessionId) reason=\(reason) detail=\(detail ?? "-")")
        resources.releaseSleepAssertion()
        DispatchQueue.main.async {
            self.fail(sessionId, message: "无法加载该视频：\(reason)", detail: detail)
        }
    }

    @discardableResult
    private func command(_ args: [String], id: UInt64 = 0) -> Int32 {
        guard let mpv = resources.mpv, !checkShuttingDown() else { return -1 }
        var cArgs = args.map { strdup($0) }
        cArgs.append(nil)
        defer {
            for ptr in cArgs where ptr != nil {
                free(ptr)
            }
        }
        var constPtrs: [UnsafePointer<CChar>?] = cArgs.map { $0.map { UnsafePointer($0) } }
        return mpv_command_async(mpv, id, &constPtrs)
    }

    private func drainEvents() {
        mpvQueue.async { [weak self] in
            guard let self, let mpv = self.resources.mpv, !self.checkShuttingDown() else { return }
            while !self.checkShuttingDown() {
                guard let eventPtr = mpv_wait_event(mpv, 0) else { break }
                let event = eventPtr.pointee
                if event.event_id == MPV_EVENT_NONE { break }
                self.handleEvent(event)
            }
        }
    }

    private func handleEvent(_ event: mpv_event) {
        let sessionId = resources.activeSessionId

        switch event.event_id {
        #if LUMINO_RENDER_CHECKS
        case MPV_EVENT_SEEK:
            DispatchQueue.main.async { self.observedSeekCount += 1 }
        #endif
        case MPV_EVENT_START_FILE:
            let entry = event.data?.assumingMemoryBound(to: mpv_event_start_file.self).pointee.playlist_entry_id
            resources.startedEntry = entry
            resources.sessionHasLoadedFile = false
            // Unpause once the new entry has started (clears keep-open EOF pause cleanly on next-episode loads).
            if let entry, entry == resources.expectedEntry, isLatestSession(sessionId) {
                setProperty("pause", resources.requestedPause)
            }

        case MPV_EVENT_FILE_LOADED:
            guard let entry = resources.startedEntry, entry == resources.expectedEntry,
                  isLatestSession(sessionId), !resources.sessionHasLoadedFile else { return }
            resources.isTransitioningSession = false
            resources.sessionHasLoadedFile = true
            resources.fileLoadedWallTime = Date()

            var duration = 0.0
            if mpv_get_property(resources.mpv, "duration", MPV_FORMAT_DOUBLE, &duration) >= 0,
               duration.isFinite && duration > 0 {
                resources.lastKnownDuration = duration
            }
            let knownDuration = resources.lastKnownDuration
            DispatchQueue.main.async {
                guard self.isLatestSession(sessionId) else { return }
                self.duration = knownDuration
                self.loadingStage = "正在准备播放…"
                self.onFileLoaded?(sessionId)
            }

            if resources.pendingExternalSubsSessionId == sessionId {
                let subs = resources.pendingExternalSubtitles
                resources.pendingExternalSubtitles = []
                for (index, sub) in subs.enumerated() {
                    if sub.url.isFileURL { addSubtitle(sub, path: sub.url.path) }
                    else if ["https", "http"].contains(sub.url.scheme?.lowercased() ?? "") {
                        resources.remoteSubtitles[-2 - index] = sub
                    }
                }
            }
            refreshTrackList(sessionId: sessionId)
            // Refresh VO & color metadata on every file load (unchanged across episode transitions)
            var refreshedMeta = false
            if let vo = getString("current-vo"), !vo.isEmpty {
                resources.cachedStats.videoOutput = vo
                refreshedMeta = true
            }
            if let gamma = getString("video-params/gamma"), !gamma.isEmpty {
                resources.cachedStats.videoColorTransfer = gamma
                refreshedMeta = true
            }
            if let matrix = getString("video-params/colormatrix"), !matrix.isEmpty {
                resources.cachedStats.videoColormatrix = matrix
                refreshedMeta = true
            }
            if refreshedMeta {
                publishStatsIfNeeded(force: true, sessionId: sessionId)
            }
            applyColorPipelineIfNeeded(sessionId: sessionId)
            // Width and height notifications may be coalesced during replacement.
            if resources.currentAnime4KMode != .off {
                applyAnime4KInternal(mode: resources.currentAnime4KMode)
            }

        case MPV_EVENT_COMMAND_REPLY:
            guard event.reply_userdata != 0, event.reply_userdata == resources.pendingSeek?.id,
                  isLatestSession(sessionId) else { return }
            if event.error < 0 {
                rejectSeek(sessionId, event.reply_userdata)
            } else {
                resources.seekAccepted = true
                if resources.restartSeen || getFlag("eof-reached") { confirmRestart(sessionId) }
            }

        case MPV_EVENT_PLAYBACK_RESTART:
            guard resources.sessionHasLoadedFile, isLatestSession(sessionId) else { return }
            resources.restartSeen = true
            confirmRestart(sessionId)

        case MPV_EVENT_END_FILE:
            if let data = event.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee {
                guard data.playlist_entry_id == resources.expectedEntry, isLatestSession(sessionId) else { return }
                if data.reason == MPV_END_FILE_REASON_EOF, resources.startedPlayback {
                    let generation = resources.seekID
                    if resources.pendingSeek != nil {
                        // No decoder restart can confirm an uncommitted position after unload.
                        rejectSeek(sessionId, generation)
                    } else {
                        DispatchQueue.main.async { self.finishEOF(sessionId, generation: generation, unloaded: true) }
                    }
                }
                resources.startedEntry = nil
                resources.sessionHasLoadedFile = false
                resources.cancelSeekVerify()
                resources.releaseSleepAssertion()
                if data.reason == MPV_END_FILE_REASON_REDIRECT, data.playlist_insert_num_entries > 0 {
                    resources.expectedEntry = data.playlist_insert_id
                } else {
                    resources.expectedEntry = nil
                }
                if data.reason == MPV_END_FILE_REASON_ERROR {
                    guard isLatestSession(sessionId) else { return }
                    let msg = String(cString: mpv_error_string(data.error))
                    let detail = resources.lastErrorDetail
                    let hint = PlaybackLogger.friendlyHint(for: detail)
                    let displayMsg = hint.map { "无法加载该视频：\($0)" } ?? "无法加载该视频：\(msg)"
                    PlaybackLogger.shared.record(
                        level: "ERROR",
                        category: "mpv",
                        message: "playback error session=\(sessionId) mpv=\(msg) detail=\(detail ?? "-")"
                    )
                    resources.isTransitioningSession = false
                    DispatchQueue.main.async { self.fail(sessionId, message: displayMsg, detail: detail) }
                }
            }

        case MPV_EVENT_LOG_MESSAGE:
            if let logMsg = event.data?.assumingMemoryBound(to: mpv_event_log_message.self).pointee {
                let prefix = logMsg.prefix.map { String(cString: $0) } ?? "mpv"
                let level = logMsg.level.map { String(cString: $0) } ?? "warn"
                let rawText = logMsg.text.map { String(cString: $0) } ?? ""
                let clean = PlaybackLogger.sanitize(rawText)
                guard !clean.isEmpty else { return }
                // Ignore harmless informational FFmpeg/HLS warnings
                if clean.contains("Disabling http_persistent due to custom io_open")
                    || clean.contains("Disabling http_multiple due to custom io_open")
                    || clean.contains("client removed during hook handling") {
                    return
                }
                PlaybackLogger.shared.record(level: level, category: prefix, message: clean)
                guard resources.startedEntry == resources.expectedEntry, resources.startedEntry != nil,
                      isLatestSession(sessionId), !clean.lowercased().contains("immediate exit requested") else { return }
                let formatted = "\(prefix): \(clean)"
                let isSpecific = PlaybackLogger.isSpecificNetworkDiagnostic(clean)
                let currentIsSpecific = resources.lastErrorDetail.map { PlaybackLogger.isSpecificNetworkDiagnostic($0) } ?? false
                if isSpecific {
                    resources.lastErrorDetail = formatted
                } else if (level == "error" || level == "fatal") && !currentIsSpecific {
                    resources.lastErrorDetail = formatted
                }
            }

        case MPV_EVENT_PROPERTY_CHANGE:
            guard let prop = event.data?.assumingMemoryBound(to: mpv_event_property.self).pointee else { return }
            let propName = String(cString: prop.name)
            let isGlobalControlProperty = (propName == "volume" || propName == "mute" || propName == "speed")
            if isGlobalControlProperty {
                guard isLatestSession(sessionId) else { return }
            } else {
                guard let entry = resources.startedEntry, entry == resources.expectedEntry,
                      isLatestSession(sessionId) else { return }
            }
            handlePropertyChange(prop, sessionId: sessionId)

        default:
            break
        }
    }

    /// Pure decision model for bounded off-target seek verification.
    /// When `PLAYBACK_RESTART` lands more than 1.5s away from `target` (e.g. HLS segment boundary
    /// or sparse keyframes), we do NOT permanently stall or blindly trust a stale restart:
    /// we re-check on `mpvQueue` until `!seeking` and the landed position is either within 1.5s,
    /// at EOF, paused & stable across consecutive checks, or playing & steadily advancing.
    enum SeekVerificationOutcome: Equatable {
        case commitNow
        case keepWaiting(nextStableTicks: Int, nextPosition: Double)
        case giveUp
    }

    static func evaluateSeekVerificationStep(
        target: Double,
        currentPosition: Double,
        previousPosition: Double,
        isSeeking: Bool,
        isPaused: Bool,
        isPausedForCache: Bool,
        isAtEOF: Bool,
        attempts: Int,
        stableTicks: Int
    ) -> SeekVerificationOutcome {
        if isAtEOF || (!isSeeking && abs(target - currentPosition) <= 1.5) {
            return .commitNow
        }
        if attempts >= 15 {
            return .giveUp
        }
        if isSeeking {
            return .keepWaiting(nextStableTicks: 0, nextPosition: currentPosition)
        }
        if isPaused {
            let nextStable = abs(currentPosition - previousPosition) <= 0.05 ? stableTicks + 1 : 0
            return nextStable >= 2
                ? .commitNow
                : .keepWaiting(nextStableTicks: nextStable, nextPosition: currentPosition)
        }
        if isPausedForCache {
            return .keepWaiting(nextStableTicks: 0, nextPosition: currentPosition)
        }
        let advancing = currentPosition > previousPosition + 0.02
        let steady = abs(currentPosition - previousPosition) <= 0.05
        if advancing {
            let nextStable = stableTicks + 1
            return nextStable >= 2
                ? .commitNow
                : .keepWaiting(nextStableTicks: nextStable, nextPosition: currentPosition)
        }
        if steady && attempts >= 4 {
            // Audio-less still frame or end-clamped stream with no cache stall.
            return .commitNow
        }
        return .keepWaiting(nextStableTicks: 0, nextPosition: currentPosition)
    }

    private func scheduleSeekVerification(sessionId sid: UInt64, seekId: UInt64, initialPosition: Double) {
        if resources.seekVerifyTimer != nil && resources.seekVerifyState?.id == seekId {
            return
        }
        resources.cancelSeekVerify()
        resources.seekVerifyState = (id: seekId, attempts: 0, stableTicks: 0, lastPosition: initialPosition)
        let timer = DispatchSource.makeTimerSource(queue: mpvQueue)
        timer.schedule(deadline: .now() + .milliseconds(120), repeating: .milliseconds(120), leeway: .milliseconds(15))
        timer.setEventHandler { [weak self] in
            guard let self else {
                timer.cancel()
                return
            }
            guard !self.checkShuttingDown(),
                  self.resources.sessionHasLoadedFile,
                  self.isLatestSession(sid),
                  let seek = self.resources.pendingSeek,
                  seek.id == seekId,
                  self.resources.seekAccepted,
                  var state = self.resources.seekVerifyState,
                  state.id == seekId else {
                self.resources.cancelSeekVerify()
                return
            }
            // After the fast window, keep sampling a slow seek until the existing
            // session watchdog expires. Never promote a stale time-pos on timeout.
            func slowRecheck() {
                state.attempts = 0
                state.stableTicks = 0
                self.resources.seekVerifyState = state
                timer.schedule(deadline: .now() + .milliseconds(400), repeating: .milliseconds(400),
                               leeway: .milliseconds(40))
            }
            state.attempts += 1
            var cur = 0.0
            let hasTime = mpv_get_property(self.resources.mpv, "time-pos", MPV_FORMAT_DOUBLE, &cur) >= 0 && cur.isFinite
            guard hasTime else {
                if state.attempts >= 15 {
                    slowRecheck()
                } else {
                    self.resources.seekVerifyState = state
                }
                return
            }
            let pos = max(0, cur)
            let outcome = Self.evaluateSeekVerificationStep(
                target: seek.target,
                currentPosition: pos,
                previousPosition: state.lastPosition,
                isSeeking: self.getFlag("seeking"),
                isPaused: self.getFlag("pause"),
                isPausedForCache: self.getFlag("paused-for-cache"),
                isAtEOF: self.getFlag("eof-reached"),
                attempts: state.attempts,
                stableTicks: state.stableTicks
            )
            switch outcome {
            case .commitNow:
                self.resources.cancelSeekVerify()
                self.confirmRestart(sid, verified: true)
            case .keepWaiting(let nextStable, let nextPos):
                state.stableTicks = nextStable
                state.lastPosition = nextPos
                self.resources.seekVerifyState = state
            case .giveUp:
                slowRecheck()
            }
        }
        resources.seekVerifyTimer = timer
        timer.resume()
    }

    // FILE_LOADED only guarantees headers. Commit a position after decoder restart,
    // and, for an explicit seek, after the matching command has also succeeded.
    private func confirmRestart(_ sid: UInt64, verified: Bool = false) {
        guard resources.sessionHasLoadedFile, isLatestSession(sid),
              resources.pendingSeek == nil || resources.seekAccepted,
              !getFlag("seeking") else { return }
        var time = 0.0
        let hasTime = mpv_get_property(resources.mpv, "time-pos", MPV_FORMAT_DOUBLE, &time) >= 0 && time.isFinite
        let sampleWall = CACurrentMediaTime()
        if !hasTime && (resources.lastKnownDuration > 0 || resources.pendingSeek != nil) { return }
        let position = hasTime ? max(0, time) : 0
        let seek = resources.pendingSeek
        let reachedEOF = getFlag("eof-reached")
        // A reply when replaying from the end can still see the previous EOF.
        // Only a seek to the tail may finish without its own restart event.
        if reachedEOF, let seek, !resources.restartSeen,
           !Self.isNaturalEnd(position: seek.target, duration: resources.lastKnownDuration, live: false) {
            return
        }
        let generation = resources.seekID
        if let seek, !verified, seek.exact, abs(seek.target - position) > 1.5 && !reachedEOF {
            // An off-target restart may be a late older seek or a genuine keyframe/HLS segment snap.
            // Run a bounded re-check on mpvQueue (works while paused too) rather than hanging until timeout.
            scheduleSeekVerification(sessionId: sid, seekId: seek.id, initialPosition: position)
            return
        }
        resources.cancelSeekVerify()
        let first = !resources.startedPlayback
        let seekable = getFlag("seekable")
        if first, let layer = resources.retainedMetalLayer {
            // A resize between VO creation and FILE_LOADED may have been skipped.
            let size = layer.drawableSize
            if let width = getInt64("osd-width"), let height = getInt64("osd-height"),
               width != Int64(size.width) || height != Int64(size.height) {
                requestVideoResize()
            }
        }
        if seek?.replay == true, !reachedEOF {
            resources.requestedPause = stateLock.withLock { desiredPause }
            setProperty("pause", resources.requestedPause)
        }
        let paused = getFlag("pause")
        let buffering = getFlag("paused-for-cache")
        resources.startedPlayback = true
        resources.pendingSeek = nil
        resources.restartSeen = false
        resources.cachePaused = buffering
        resources.lastTimePosPublishAt = 0
        resources.lastPublishedTimePos = position
        if reachedEOF {
            resources.releaseSleepAssertion()
            resources.cancelSubPosTimer()
        } else if !paused && !buffering { resources.acquireSleepAssertion() }
        if first || seek != nil {
            PlaybackLogger.shared.record(level: "info", category: "playback",
                message: "restart session=\(sid) seek=\(seek?.id ?? 0)")
        }
        DispatchQueue.main.async {
            guard self.isLatestSession(sid),
                  seek.map({ self.seekGeneration == $0.id }) ?? (self.pendingPosition == nil) else { return }
            guard generation == self.seekGeneration, !self.isAtEOF || seek != nil else { return }
            let discontinuity = first || seek != nil || self.isAtEOF
            self.pendingPosition = nil
            self.isAtEOF = false
            if !paused && self.isPaused { self.resumeMonitor() }
            self.isPaused = paused
            self.pauseIntent = paused
            self.isPlaying = !paused
            self.isSeekable = seekable
            self.hasLoadedFile = true
            self.isBuffering = buffering
            self.loadingStage = "正在缓冲…"
            self.lastAdvance = CACurrentMediaTime()
            if discontinuity {
                self.timelineID &+= 1
            }
            #if LUMINO_CHECKS
            if verified { self.verifiedSeekCount += 1 }
            #endif
            self.timePosWallTime = sampleWall
            self.timePos = position
            self.onPlaybackRestart?(sid, position)
            if reachedEOF { self.finishEOF(sid, generation: generation) }
        }
    }

    // Main queue only. A final seek may deliver EOF before restart, or both
    // the property and END_FILE may arrive for the same playback cycle.
    private func finishEOF(_ sid: UInt64, generation: UInt64, unloaded: Bool = false) {
        guard isLatestSession(sid), generation == seekGeneration, pendingPosition == nil,
              hasLoadedFile else { return }
        // END_FILE may follow eof-reached. Retire the file even if completion
        // has already been reported, without scheduling auto-advance twice.
        if unloaded { hasLoadedFile = false }
        guard !isAtEOF else { return }
        isAtEOF = true
        isPlaying = false
        isPaused = true
        isBuffering = false
        onEOFReached?(sid)
    }

    private static let directSubtitleSession = EmbyTransport.directSession(subtitleSession)
    private static let subtitleSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 45
        return URLSession(configuration: config)
    }()

    // The video may be hosted by a CDN. Resolve each subtitle with its own
    // credentials, then transfer only a local file to mpv.
    private func fetchRemoteSubtitle(_ id: Int, _ sub: ExternalSubtitleTrack, sessionId: UInt64, manual: Bool) {
        resources.subtitleTasks.forEach { $0.cancel() }
        resources.requestedSubtitle = id
        resources.requestedSubtitleWasManual = manual
        let task = Task.detached(priority: .utility) { [weak self] in
            var req = URLRequest(url: sub.url)
            req.allHTTPHeaderFields = sub.headers
            let policy = OriginPolicy(sub.url, allowSelfSigned: sub.allowSelfSigned, allowsPublicRedirect: true)
            do {
                let route = sub.isEmby
                    ? EmbyTransport.shared.route(for: sub.url, system: Self.subtitleSession, direct: Self.directSubtitleSession)
                    : EmbyTransport.Route(Self.subtitleSession)
                let (data, response) = try await LimitedTransfer(policy, limit: 32 * 1024 * 1024).fetch(req, via: route)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), !data.isEmpty else {
                    throw URLError(.badServerResponse)
                }
                guard !Task.isCancelled, let self else { return }
                let knownExts: Set<String> = ["srt", "vtt", "ass", "ssa", "sub", "sup", "idx", "smi"]
                let explicitExt = sub.fileExtension?.lowercased() ?? ""
                let pathExt = sub.url.pathExtension.lowercased()
                let queryFmt = URLComponents(url: sub.url, resolvingAgainstBaseURL: false)?
                    .queryItems?
                    .first(where: { $0.name.lowercased() == "fmt" })?
                    .value?.lowercased() ?? ""
                let suffix: String
                if knownExts.contains(explicitExt) {
                    suffix = explicitExt
                } else if knownExts.contains(pathExt) {
                    suffix = pathExt
                } else if knownExts.contains(queryFmt) {
                    suffix = queryFmt
                } else {
                    suffix = "srt"
                }
                let target = FileManager.default.temporaryDirectory
                    .appendingPathComponent("lumino-\(UUID().uuidString).\(suffix)")
                try data.write(to: target, options: .withoutOverwriting)
                self.submitSubtitle(sub, id: id, file: target, sessionId: sessionId)
            } catch {
                // Subtitle failures should not interrupt video playback.
                guard !Task.isCancelled else { return }
                self?.notifySubtitleFailure(sessionId)
            }
        }
        resources.subtitleTasks = [task]
    }

    private func notifySubtitleFailure(_ sessionId: UInt64) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isLatestSession(sessionId) else { return }
            self.onSubtitleFailure?()
        }
    }

    private func submitSubtitle(_ sub: ExternalSubtitleTrack, id: Int, file: URL, sessionId: UInt64) {
        mpvQueue.async { [weak self] in
            guard let self, !self.checkShuttingDown(), self.resources.sessionHasLoadedFile,
                  self.resources.activeSessionId == sessionId, self.isLatestSession(sessionId),
                  self.resources.requestedSubtitle == id else {
                try? FileManager.default.removeItem(at: file)
                return
            }
            let wasManual = self.resources.requestedSubtitleWasManual
            var shouldSelect = wasManual
            if !wasManual {
                // Re-verify auto-pick eligibility even if download took longer than the 12s grace window,
                // without ever overriding a manual user choice, manual subtitle disable, or `.firstAvailable` semantics.
                if self.resources.autoSelectSubtitle && !self.resources.userManuallySelectedSub {
                    let candidateTrack = MPVTrack(
                        id: id,
                        type: "sub",
                        title: sub.title,
                        lang: sub.language,
                        codec: sub.fileExtension,
                        isSelected: false,
                        isDefault: false,
                        isExternal: true
                    )
                    let existingSubs = self.currentEmbeddedSubtitleTracksOnQueue()
                    if let winner = Self.pickBestSubtitle(
                        from: existingSubs + [candidateTrack],
                        preference: self.resources.preferredSubtitleLang
                    ), winner.track.id == id {
                        shouldSelect = true
                        self.resources.bestAutoSubScore = max(self.resources.bestAutoSubScore, winner.score)
                    }
                }
            }
            self.resources.tempSubtitleFiles.append(file)
            self.resources.remoteSubtitles.removeValue(forKey: id)
            self.resources.requestedSubtitle = nil
            self.resources.requestedSubtitleWasManual = false
            self.addSubtitle(sub, path: file.path, select: shouldSelect)
        }
    }

    private func currentEmbeddedSubtitleTracksOnQueue() -> [MPVTrack] {
        guard let mpv = resources.mpv else { return [] }
        var owned = mpv_node()
        guard mpv_get_property(mpv, "track-list", MPV_FORMAT_NODE, &owned) >= 0 else { return [] }
        defer { mpv_free_node_contents(&owned) }
        guard owned.format == MPV_FORMAT_NODE_ARRAY, let list = owned.u.list?.pointee else { return [] }
        var subs: [MPVTrack] = []
        for i in 0..<Int(list.num) {
            guard let row = list.values?[i], row.format == MPV_FORMAT_NODE_MAP,
                  let fields = row.u.list?.pointee, let keys = fields.keys, let values = fields.values else { continue }
            var strings: [String: String] = [:]
            var flags = Set<String>()
            var id = 0
            for j in 0..<Int(fields.num) {
                guard let key = keys[j] else { continue }
                let name = String(cString: key)
                let value = values[j]
                if name == "id", value.format == MPV_FORMAT_INT64 { id = Int(value.u.int64) }
                if value.format == MPV_FORMAT_FLAG && value.u.flag != 0 { flags.insert(name) }
                if value.format == MPV_FORMAT_STRING, let str = value.u.string,
                   name == "type" || name == "title" || name == "lang" || name == "codec" {
                    strings[name] = String(cString: str)
                }
            }
            guard strings["type"] == "sub", id > 0 else { continue }
            subs.append(MPVTrack(
                id: id, type: "sub", title: strings["title"], lang: strings["lang"],
                codec: strings["codec"], isSelected: flags.contains("selected"),
                isDefault: flags.contains("default"), isExternal: flags.contains("external")
            ))
        }
        return subs
    }

    private func addSubtitle(_ sub: ExternalSubtitleTrack, path: String, select: Bool = false) {
        var args = ["sub-add", path, select ? "select" : "auto", sub.title]
        if let lang = sub.language?.trimmingCharacters(in: .whitespacesAndNewlines), !lang.isEmpty {
            args.append(lang)
        }
        command(args)
    }

    private func readCurrentTimePosOnQueue() -> (position: Double, wallTime: CFTimeInterval)? {
        guard resources.startedPlayback,
              resources.pendingSeek == nil,
              resources.sessionHasLoadedFile,
              !resources.isTransitioningSession,
              let mpv = resources.mpv else { return nil }
        var cur = 0.0
        guard mpv_get_property(mpv, "time-pos", MPV_FORMAT_DOUBLE, &cur) >= 0,
              cur.isFinite, cur >= 0 else { return nil }
        let now = CACurrentMediaTime()
        resources.lastTimePosPublishAt = now
        resources.lastPublishedTimePos = cur
        return (cur, now)
    }

    private func handlePropertyChange(_ prop: mpv_event_property, sessionId: UInt64) {
        let name = String(cString: prop.name)
        switch name {
        case "seeking":
            // A paused seek may have no more time-pos events after the cache recovers.
            // Recheck only after the latest command and decoder restart agree.
            if resources.restartSeen, resources.pendingSeek != nil, resources.seekAccepted,
               prop.format == MPV_FORMAT_FLAG, prop.data?.assumingMemoryBound(to: CInt.self).pointee == 0 {
                confirmRestart(sessionId)
            }
        case "time-pos":
            if resources.restartSeen { confirmRestart(sessionId) }
            guard resources.startedPlayback, resources.pendingSeek == nil, resources.sessionHasLoadedFile, !resources.isTransitioningSession, isLatestSession(sessionId) else { return }
            if prop.format == MPV_FORMAT_DOUBLE, let ptr = prop.data?.assumingMemoryBound(to: Double.self) {
                let val = ptr.pointee
                guard val.isFinite, val >= 0 else { return }
                let now = CACurrentMediaTime()
                let publishInterval = resources.currentSpeed > 1.5 ? 0.10 : 0.18
                let shouldPublishUI = (now - resources.lastTimePosPublishAt >= publishInterval) || abs(val - resources.lastPublishedTimePos) >= 1.0
                let shouldTickProgress = (now - resources.lastProgressCallbackAt >= 1.0)
                guard shouldPublishUI || shouldTickProgress else { return }

                if shouldPublishUI {
                    resources.lastTimePosPublishAt = now
                    resources.lastPublishedTimePos = val
                }
                if shouldTickProgress {
                    resources.lastProgressCallbackAt = now
                }
                let dur = resources.lastKnownDuration
                let pausedForCache = resources.cachePaused
                let generation = resources.seekID
                DispatchQueue.main.async {
                    guard self.isLatestSession(sessionId), self.pendingPosition == nil, self.hasLoadedFile,
                          generation == self.seekGeneration else { return }
                    let clearedBuffering = (!pausedForCache && val != self.timePos && self.isBuffering)
                    if clearedBuffering {
                        self.isBuffering = false
                    }
                    if shouldPublishUI || clearedBuffering {
                        self.timePosWallTime = now
                        self.timePos = val
                    }
                    if shouldTickProgress {
                        self.onProgressTick?(sessionId, val, dur > 0 ? dur : self.duration)
                    }
                }
            }
        case "seekable":
            guard resources.startedPlayback, resources.sessionHasLoadedFile, prop.format == MPV_FORMAT_FLAG,
                  let value = prop.data?.assumingMemoryBound(to: CInt.self).pointee else { return }
            DispatchQueue.main.async {
                guard self.isLatestSession(sessionId) else { return }
                self.isSeekable = value != 0
            }
        case "duration":
            guard resources.sessionHasLoadedFile, !resources.isTransitioningSession, isLatestSession(sessionId) else { return }
            if prop.format == MPV_FORMAT_DOUBLE, let ptr = prop.data?.assumingMemoryBound(to: Double.self) {
                let val = ptr.pointee
                resources.lastKnownDuration = val
                DispatchQueue.main.async {
                    guard self.isLatestSession(sessionId) else { return }
                    self.duration = val
                }
            }
        case "pause":
            if prop.format == MPV_FORMAT_FLAG, let ptr = prop.data?.assumingMemoryBound(to: CInt.self) {
                let paused = ptr.pointee != 0
                guard resources.startedPlayback else { return }
                if paused { resources.releaseSleepAssertion() }
                else if !resources.cachePaused && resources.pendingSeek == nil { resources.acquireSleepAssertion() }
                let freshPos = readCurrentTimePosOnQueue()
                let generation = resources.seekID
                DispatchQueue.main.async {
                    guard self.isLatestSession(sessionId), generation == self.seekGeneration, !self.isAtEOF else { return }
                    if !paused && self.isPaused { self.resumeMonitor() }
                    if let freshPos, self.pendingPosition == nil, self.hasLoadedFile, generation == self.seekGeneration {
                        self.timePosWallTime = freshPos.wallTime
                        self.timePos = freshPos.position
                    }
                    self.isPaused = paused
                    self.pauseIntent = paused
                    self.isPlaying = !paused
                }
            }
        case "paused-for-cache":
            if prop.format == MPV_FORMAT_FLAG, let ptr = prop.data?.assumingMemoryBound(to: CInt.self) {
                let buf = ptr.pointee != 0
                resources.cachePaused = buf
                if !buf && resources.restartSeen && resources.pendingSeek != nil {
                    confirmRestart(sessionId)
                }
                guard resources.startedPlayback, resources.pendingSeek == nil else { return }
                if buf { resources.releaseSleepAssertion() }
                else if !getFlag("pause") { resources.acquireSleepAssertion() }
                let freshPos = readCurrentTimePosOnQueue()
                let generation = resources.seekID
                DispatchQueue.main.async {
                    guard self.isLatestSession(sessionId), self.pendingPosition == nil, self.hasLoadedFile else { return }
                    self.loadingStage = "正在缓冲…"
                    if let freshPos, generation == self.seekGeneration {
                        self.timePosWallTime = freshPos.wallTime
                        self.timePos = freshPos.position
                    }
                    self.isBuffering = buf
                }
            }
        case "cache-buffering-state":
            if prop.format == MPV_FORMAT_INT64, let ptr = prop.data?.assumingMemoryBound(to: Int64.self) {
                let pct = max(0, min(100, Int(ptr.pointee)))
                DispatchQueue.main.async {
                    guard self.isLatestSession(sessionId) else { return }
                    self.bufferingPercent = pct
                }
            }
        case "volume":
            if prop.format == MPV_FORMAT_DOUBLE, let ptr = prop.data?.assumingMemoryBound(to: Double.self) {
                let val = ptr.pointee
                DispatchQueue.main.async { if self.isLatestSession(sessionId) { self.volume = val } }
            }
        case "mute":
            if prop.format == MPV_FORMAT_FLAG, let ptr = prop.data?.assumingMemoryBound(to: CInt.self) {
                let val = ptr.pointee != 0
                DispatchQueue.main.async { if self.isLatestSession(sessionId) { self.isMuted = val } }
            }
        case "speed":
            if prop.format == MPV_FORMAT_DOUBLE, let ptr = prop.data?.assumingMemoryBound(to: Double.self) {
                let val = ptr.pointee
                resources.currentSpeed = max(0.1, min(8.0, val))
                let freshPos = readCurrentTimePosOnQueue()
                let generation = resources.seekID
                DispatchQueue.main.async {
                    guard self.isLatestSession(sessionId) else { return }
                    if let freshPos, self.pendingPosition == nil, self.hasLoadedFile, generation == self.seekGeneration {
                        self.timePosWallTime = freshPos.wallTime
                        self.timePos = freshPos.position
                    }
                    self.speed = val
                }
            }
        case "sub-delay":
            if prop.format == MPV_FORMAT_DOUBLE, let ptr = prop.data?.assumingMemoryBound(to: Double.self) {
                let val = ptr.pointee
                DispatchQueue.main.async { if self.isLatestSession(sessionId) { self.subtitleDelay = val } }
            }
        case "eof-reached":
            guard resources.sessionHasLoadedFile, !resources.isTransitioningSession, isLatestSession(sessionId) else { return }
            if prop.format == MPV_FORMAT_FLAG, let ptr = prop.data?.assumingMemoryBound(to: CInt.self) {
                guard ptr.pointee != 0, resources.startedPlayback else { return }
                if resources.pendingSeek != nil {
                    if resources.seekAccepted && getFlag("eof-reached") { confirmRestart(sessionId) }
                    return
                }
                resources.releaseSleepAssertion()
                resources.cancelSubPosTimer()
                let generation = resources.seekID
                DispatchQueue.main.async { self.finishEOF(sessionId, generation: generation) }
            }
        case "track-list":
            guard resources.sessionHasLoadedFile, !resources.isTransitioningSession, isLatestSession(sessionId) else { return }
            let snapshot = prop.format == MPV_FORMAT_NODE ? prop.data?.assumingMemoryBound(to: mpv_node.self).pointee : nil
            refreshTrackList(sessionId: sessionId, snapshot: snapshot)
        case "video-params/w":
            if prop.format == MPV_FORMAT_INT64, let ptr = prop.data?.assumingMemoryBound(to: Int64.self) {
                resources.cachedStats.videoWidth = Int(ptr.pointee)
                if resources.sessionHasLoadedFile, resources.currentAnime4KMode != .off {
                    applyAnime4KInternal(mode: resources.currentAnime4KMode, sizeChanged: true)
                }
                publishStatsIfNeeded(force: true, sessionId: sessionId)
            }
        case "video-params/h":
            if prop.format == MPV_FORMAT_INT64, let ptr = prop.data?.assumingMemoryBound(to: Int64.self) {
                let h = Int(ptr.pointee)
                if resources.sessionHasLoadedFile, resources.currentAnime4KMode != .off {
                    applyAnime4KInternal(mode: resources.currentAnime4KMode, sizeChanged: true)
                }
                resources.cachedStats.videoHeight = h
                if resources.cachedStats.videoOutput.isEmpty, let vo = getString("current-vo"), !vo.isEmpty {
                    resources.cachedStats.videoOutput = vo
                }
                if resources.cachedStats.videoColorTransfer.isEmpty, let gamma = getString("video-params/gamma"), !gamma.isEmpty {
                    resources.cachedStats.videoColorTransfer = gamma
                }
                if resources.cachedStats.videoColormatrix.isEmpty, let matrix = getString("video-params/colormatrix"), !matrix.isEmpty {
                    resources.cachedStats.videoColormatrix = matrix
                }
                applyColorPipelineIfNeeded(sessionId: sessionId)
                publishStatsIfNeeded(force: true, sessionId: sessionId)
            }
        case "video-codec":
            if prop.format == MPV_FORMAT_STRING, let cstr = prop.data?.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee {
                resources.cachedStats.videoCodec = String(cString: cstr)
                publishStatsIfNeeded(force: resources.statsPanelVisible, sessionId: sessionId)
            }
        case "audio-codec-name":
            if prop.format == MPV_FORMAT_STRING, let cstr = prop.data?.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee {
                resources.cachedStats.audioCodec = String(cString: cstr)
                publishStatsIfNeeded(force: resources.statsPanelVisible, sessionId: sessionId)
            }
        case "hwdec-current":
            if prop.format == MPV_FORMAT_STRING, let cstr = prop.data?.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee {
                resources.cachedStats.hwdecCurrent = String(cString: cstr)
                publishStatsIfNeeded(force: true, sessionId: sessionId)
            }
        case "estimated-vf-fps":
            if prop.format == MPV_FORMAT_DOUBLE, let ptr = prop.data?.assumingMemoryBound(to: Double.self) {
                resources.cachedStats.fps = ptr.pointee
                publishStatsIfNeeded(force: false, sessionId: sessionId)
            }
        case "frame-drop-count":
            if prop.format == MPV_FORMAT_INT64, let ptr = prop.data?.assumingMemoryBound(to: Int64.self) {
                resources.cachedStats.droppedFrames = Int(ptr.pointee)
                publishStatsIfNeeded(force: false, sessionId: sessionId)
            }
        case "cache-speed":
            if prop.format == MPV_FORMAT_INT64, let ptr = prop.data?.assumingMemoryBound(to: Int64.self) {
                let kbps = Double(ptr.pointee) / 1024.0
                resources.cachedStats.cacheSpeedKBps = kbps
                stateLock.withLock { latestCacheSpeedKBpsValue = kbps }
                publishStatsIfNeeded(force: false, sessionId: sessionId)
            }
        case "video-bitrate":
            if prop.format == MPV_FORMAT_DOUBLE, let ptr = prop.data?.assumingMemoryBound(to: Double.self) {
                resources.cachedStats.videoBitrateMbps = ptr.pointee / 1_000_000.0
                publishStatsIfNeeded(force: false, sessionId: sessionId)
            }
        case "current-vo":
            if prop.format == MPV_FORMAT_STRING, let cstr = prop.data?.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee {
                resources.cachedStats.videoOutput = String(cString: cstr)
                publishStatsIfNeeded(force: true, sessionId: sessionId)
            }
        case "video-params/gamma":
            if prop.format == MPV_FORMAT_STRING, let cstr = prop.data?.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee {
                resources.cachedStats.videoColorTransfer = String(cString: cstr)
                applyColorPipelineIfNeeded(sessionId: sessionId)
                publishStatsIfNeeded(force: true, sessionId: sessionId)
            }
        case "video-params/colormatrix":
            if prop.format == MPV_FORMAT_STRING, let cstr = prop.data?.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee {
                resources.cachedStats.videoColormatrix = String(cString: cstr)
                applyColorPipelineIfNeeded(sessionId: sessionId)
                publishStatsIfNeeded(force: true, sessionId: sessionId)
            }
        default:
            break
        }
    }

    private func publishStatsIfNeeded(force: Bool, sessionId: UInt64) {
        guard isLatestSession(sessionId) else { return }
        if !force {
            guard resources.statsPanelVisible else { return }
            let now = CACurrentMediaTime()
            guard now - resources.lastStatsPublishAt >= 1.0 else { return }
            resources.lastStatsPublishAt = now
        }
        let snapshot = resources.cachedStats
        DispatchQueue.main.async {
            guard self.isLatestSession(sessionId) else { return }
            self.stats = snapshot
        }
    }

    // Borrowed event nodes are consumed synchronously. Only native Swift values
    // may cross the next mpv_wait_event boundary.
    private func refreshTrackList(sessionId: UInt64, snapshot: mpv_node? = nil) {
        guard let mpv = resources.mpv, !checkShuttingDown(), isLatestSession(sessionId) else { return }
        var owned = mpv_node()
        if snapshot == nil, mpv_get_property(mpv, "track-list", MPV_FORMAT_NODE, &owned) < 0 { return }
        defer { if snapshot == nil { mpv_free_node_contents(&owned) } }
        let node = snapshot ?? owned
        guard node.format == MPV_FORMAT_NODE_ARRAY, let list = node.u.list?.pointee else { return }
        var audios: [MPVTrack] = []
        var subs: [MPVTrack] = []
        var selectedAid = -1
        var selectedSid = -1
        for i in 0..<Int(list.num) {
            guard let row = list.values?[i], row.format == MPV_FORMAT_NODE_MAP,
                  let fields = row.u.list?.pointee, let keys = fields.keys, let values = fields.values else { continue }
            var strings: [String: String] = [:]
            var flags = Set<String>()
            var id = 0
            for j in 0..<Int(fields.num) {
                guard let key = keys[j] else { continue }
                let name = String(cString: key)
                let value = values[j]
                if name == "id", value.format == MPV_FORMAT_INT64 { id = Int(value.u.int64) }
                if value.format == MPV_FORMAT_FLAG && value.u.flag != 0 { flags.insert(name) }
                if value.format == MPV_FORMAT_STRING, let str = value.u.string,
                   name == "type" || name == "title" || name == "lang" || name == "codec" {
                    strings[name] = String(cString: str)
                }
            }
            guard let type = strings["type"], id > 0 else { continue }
            let track = MPVTrack(id: id, type: type, title: strings["title"], lang: strings["lang"],
                                 codec: strings["codec"], isSelected: flags.contains("selected"),
                                 isDefault: flags.contains("default"), isExternal: flags.contains("external"))
            if type == "audio" {
                audios.append(track)
                if track.isSelected { selectedAid = id }
            } else if type == "sub" {
                subs.append(track)
                if track.isSelected { selectedSid = id }
            }
        }
        // Negative IDs exist only in this view model, never as mpv sid values.
        let remote = resources.remoteSubtitles.keys.sorted(by: >).compactMap { id -> MPVTrack? in
            guard let sub = resources.remoteSubtitles[id] else { return nil }
            return MPVTrack(id: id, type: "sub", title: sub.title, lang: sub.language, codec: sub.fileExtension,
                            isSelected: false, isDefault: false, isExternal: true)
        }
        if snapshot == nil && resources.autoSelectSubtitle && !resources.userManuallySelectedSub,
           let winner = Self.pickBestSubtitle(from: subs + remote, preference: resources.preferredSubtitleLang),
           let sub = resources.remoteSubtitles[winner.track.id] {
            fetchRemoteSubtitle(winner.track.id, sub, sessionId: sessionId, manual: false)
        }

        // Smart auto-pick with late-arrival upgrade support (P1-11):
        // Allows late-loaded external preferred-language subtitles to replace an earlier lower-scoring embedded track
        // within 12s of FILE_LOADED, until the user manually chooses or disables subtitles.
        if resources.autoSelectSubtitle && !resources.userManuallySelectedSub && !subs.isEmpty {
            if let best = Self.pickBestSubtitle(from: subs, preference: resources.preferredSubtitleLang) {
                let withinGraceWindow = Date().timeIntervalSince(resources.fileLoadedWallTime) <= 12.0
                let isFirstAutoPick = resources.bestAutoSubScore == Int.min
                let currentSelectedScore: Int = {
                    if let cur = subs.first(where: { $0.id == selectedSid }) {
                        return Self.subtitleScore(cur, preference: resources.preferredSubtitleLang)
                    }
                    return Int.min
                }()
                let baselineScore = max(resources.bestAutoSubScore, currentSelectedScore)

                if selectedSid <= 0 || isFirstAutoPick || (withinGraceWindow && best.score > baselineScore && best.track.id != selectedSid) {
                    if best.track.id != selectedSid {
                        selectedSid = best.track.id
                        setProperty("sid", "\(best.track.id)")
                    }
                    resources.bestAutoSubScore = best.score
                } else if selectedSid > 0 && resources.bestAutoSubScore == Int.min {
                    resources.bestAutoSubScore = currentSelectedScore
                }
            }
        }

        DispatchQueue.main.async {
            guard self.isLatestSession(sessionId) else { return }
            self.audioTracks = audios
            self.subtitleTracks = subs + remote
            self.currentAudioId = selectedAid
            self.currentSubtitleId = selectedSid
        }
    }

    static func subtitleScore(_ t: MPVTrack, preference: SubtitleLanguagePreference) -> Int {
        if preference == .firstAvailable {
            return (t.isDefault ? 10 : 0) + (t.isExternal ? 4 : 0)
        }

        let lang = (t.lang ?? "").lowercased()
        let title = (t.title ?? "").lowercased()
        let tokens = Set(title.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        var s = 0

        switch preference {
        case .simplifiedChinese:
            if lang == "chs" || lang == "sc" || lang == "zh-cn" || lang == "zh-hans" || title.contains("简") || tokens.contains("chs") || tokens.contains("sc") || title.contains("双语") {
                s += 100
            } else if lang == "zh" || lang == "chi" || lang == "zho" || title.contains("中") || tokens.contains("chinese") {
                s += 75
            } else if lang == "cht" || lang == "tc" || lang == "zh-tw" || lang == "zh-hk" || lang == "zh-hant" || title.contains("繁") || tokens.contains("cht") || tokens.contains("tc") {
                s += 55
            }
        case .traditionalChinese:
            if lang == "cht" || lang == "tc" || lang == "zh-tw" || lang == "zh-hk" || lang == "zh-hant" || title.contains("繁") || tokens.contains("cht") || tokens.contains("tc") {
                s += 100
            } else if lang == "zh" || lang == "chi" || lang == "zho" || title.contains("中") || tokens.contains("chinese") {
                s += 75
            } else if lang == "chs" || lang == "sc" || lang == "zh-cn" || lang == "zh-hans" || title.contains("简") || tokens.contains("chs") || tokens.contains("sc") {
                s += 55
            }
        case .english:
            if lang == "en" || lang == "eng" || lang == "en-us" || lang == "en-gb" || tokens.contains("eng") || tokens.contains("english") || title.contains("英") {
                s += 100
            }
        case .firstAvailable:
            break
        }

        if let codec = t.codec?.lowercased(), codec.contains("ass") || codec.contains("ssa") || codec.contains("srt") || codec.contains("subrip") || codec.contains("vtt") {
            s += 8
        }
        if t.isDefault { s += 6 }
        if t.isExternal { s += 4 }
        return s
    }

    static func pickBestSubtitle(from tracks: [MPVTrack], preference: SubtitleLanguagePreference) -> (track: MPVTrack, score: Int)? {
        guard !tracks.isEmpty else { return nil }
        if preference == .firstAvailable {
            let chosen = tracks.first(where: { $0.isDefault }) ?? tracks[0]
            return (chosen, subtitleScore(chosen, preference: preference))
        }

        var bestTrack = tracks[0]
        var bestScore = subtitleScore(bestTrack, preference: preference)
        for t in tracks.dropFirst() {
            let sc = subtitleScore(t, preference: preference)
            // Keep stable traversal order on tie so descending negative remote IDs (-2, -3, ...)
            // never invert preference toward the last candidate.
            if sc > bestScore {
                bestTrack = t
                bestScore = sc
            }
        }
        return (bestTrack, bestScore)
    }

    private func getString(_ prop: String) -> String? {
        guard let mpv = resources.mpv else { return nil }
        guard let cstr = mpv_get_property_string(mpv, prop) else { return nil }
        defer { mpv_free(cstr) }
        return String(cString: cstr)
    }

    private func getInt64(_ prop: String) -> Int64? {
        guard let mpv = resources.mpv else { return nil }
        var val: Int64 = 0
        guard mpv_get_property(mpv, prop, MPV_FORMAT_INT64, &val) >= 0 else { return nil }
        return val
    }

    private func getFlag(_ prop: String) -> Bool {
        guard let mpv = resources.mpv else { return false }
        var val: CInt = 0
        guard mpv_get_property(mpv, prop, MPV_FORMAT_FLAG, &val) >= 0 else { return false }
        return val != 0
    }
}
