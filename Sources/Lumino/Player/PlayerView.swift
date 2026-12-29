import SwiftUI
import AppKit
import QuartzCore
import UniformTypeIdentifiers

enum PlayerSidePanel: Equatable {
    case none
    case tracks
    case danmaku
    case episodes
    case stats
}

struct PlayerView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.luminoPalette) private var palette
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private func hudBackground(_ material: Material = .ultraThin) -> AnyShapeStyle {
        if reduceTransparency || store.preferences.reduceTransparency {
            return AnyShapeStyle(Color(white: 0.10))
        }
        return AnyShapeStyle(material)
    }

    let request: PlaybackRequest
    let onClose: () -> Void

    @StateObject private var mpv = MPVController()
    @StateObject private var nowPlaying = NowPlayingController()
    @State private var hidPointer = false
    @State private var currentRequest: PlaybackRequest

    // PlaybackRequest compares by launch ID. A late season response changes
    // navigation without changing the playing media or restarting its task.
    private struct EpisodeQueue: Equatable {
        let items: [EmbyMediaItem]
        let index: Int

        var hasPrevious: Bool { items.indices.contains(index) && index > 0 }
        var hasNext: Bool { items.indices.contains(index) && index < items.count - 1 }
    }
    @State private var episodes: EpisodeQueue
    @State private var sessionSpeed = 1.0
    @State private var lastSpeed = 1.5

    @State private var showControls: Bool = true
    @State private var hideControlsTask: Task<Void, Never>?
    @State private var lastHoverWakeAt: CFTimeInterval = 0
    @State private var activePanel: PlayerSidePanel = .none
    @State private var showAnime4KPopover: Bool = false
    @State private var showSpeedPopover: Bool = false
    @State private var showAspectPopover: Bool = false

    @State private var isScrubbing: Bool = false
    @State private var scrubTime: Double = 0
    @State private var isFullscreen: Bool = false

    // Danmaku runtime state
    @State private var danmakuComments: [DanmakuComment] = []
    @State private var danmakuStatusText: String = "正在自动匹配弹幕..."
    @State private var danmakuCandidates: [DanmakuCandidate] = []
    @State private var danmakuSearchQuery: String = ""
    @State private var danmakuBiliURLInput: String = ""
    @State private var isLoadingDanmaku: Bool = false
    @State private var selectedCandidateId: String?
    @State private var danmakuTask: Task<Void, Never>?
    @State private var danmakuRequestId: Int = 0

    // Session, episode switching & reporting state (P1-02, P1-03, P1-04, P2-05)
    @State private var activeSessionId: UInt64 = 0
    @State private var reportID = UUID()
    // load() publishes its requested start before decode. Keep the last real position
    // through chained transport retries until the replacement produces a frame.
    @State private var retryCheckpoint: Double?
    private var confirmedPosition: Double { retryCheckpoint ?? mpv.timePos }
    @State private var episodeLoadTask: Task<Void, Never>?
    @State private var proxySlowMonitorTask: Task<Void, Never>?
    @State private var episodeLoadVersion: Int = 0
    @State private var isPlayerAlive: Bool = false
    private enum PlaybackPhase { case loading, running, ended, closed }
    @State private var playbackPhase: PlaybackPhase = .loading
    @State private var refreshQueued = false

    // Next-episode countdown & OSD feedback
    @State private var osdBanner: String?
    @State private var osdTask: Task<Void, Never>?
    @State private var episodeFilter = ""
    @State private var listRetry = 0
    @State private var episodeListStatus: String?
    @State private var switchingEpisode = false
    @State private var previewAttempts = 0
    @State private var previewRetryAfter: TimeInterval = 0
    @State private var previewTask: Task<Void, Never>?
    @State private var preview: RangeStream.Preview?
    @State private var skipAutoNext = false
    @State private var showTailPrompt = false
    @State private var nextEpisodeCountdown: Int?
    @State private var nextEpisodeTask: Task<Void, Never>?
    @State private var keyMonitor: Any?
    @State private var preferenceSaveTask: Task<Void, Never>?
    @State private var sessionProgress: [String: Double] = [:]
    @State private var lastServerReportTime: Date = .distantPast

    private let speedOptions: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]

    init(request: PlaybackRequest, onClose: @escaping () -> Void) {
        self.request = request
        self.onClose = onClose
        _currentRequest = State(initialValue: request)
        _episodes = State(initialValue: EpisodeQueue(items: request.playlist, index: request.currentIndex))
    }

    private var canBrowseEpisodes: Bool {
        currentRequest.localPlaylist.count > 1 || episodes.items.count > 1 || currentRequest.embyItem?.type == "Episode"
    }

    private var hasPreviousEpisode: Bool {
        currentRequest.isLocal ? episodes.index > 0 : episodes.hasPrevious
    }

    private var hasNextEpisode: Bool {
        currentRequest.isLocal ? currentRequest.localPlaylist.indices.contains(episodes.index + 1) : episodes.hasNext
    }

    private var isHUDVisible: Bool {
        showControls || activePanel != .none || showAnime4KPopover || showSpeedPopover || showAspectPopover
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Native Apple Silicon libmpv Metal/Vulkan (gpu-next + libplacebo + libdovi) layer
            MPVVideoView(
                controller: mpv,
                enableHDRNativeOutput: store.preferences.enableHDRNativeOutput
            )
            .ignoresSafeArea()

            // High-FPS SwiftUI Danmaku overlay
            DanmakuOverlayView(
                comments: danmakuComments,
                currentTime: mpv.timePos,
                currentTimeWallTime: mpv.timePosWallTime,
                isPlaying: mpv.isPlaying,
                isBuffering: mpv.isBuffering || isScrubbing,
                speed: mpv.speed,
                settings: store.preferences.danmaku,
                hudVisible: isHUDVisible,
                timelineID: mpv.timelineID
            )
            .ignoresSafeArea()

            // Interaction capture surface (click to toggle play / double click fullscreen / hover to wake HUD)
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    toggleFullscreen()
                }
                .onTapGesture(count: 1) {
                    if activePanel != .none {
                        withAnimation(.easeOut(duration: 0.2)) { activePanel = .none }
                    } else {
                        cancelNextEpisodeCountdown()
                        togglePlayback(showStatus: true)
                    }
                    wakeControls()
                }
                .onContinuousHover { phase in
                    switch phase {
                    case .active:
                        let now = CACurrentMediaTime()
                        // Wake immediately if hidden; throttle timer resets (~4Hz) while HUD is already visible
                        if !showControls || now - lastHoverWakeAt >= 0.25 {
                            lastHoverWakeAt = now
                            wakeControls()
                        }
                    case .ended:
                        break
                    }
                }

            // Buffering indicator
            if mpv.isBuffering && mpv.errorMessage == nil {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.large)
                        .tint(palette.primary)
                    Text(mpv.hasLoadedFile && mpv.pendingPosition == nil && (1...99).contains(mpv.bufferingPercent)
                         ? "正在缓冲 \(mpv.bufferingPercent)%" : mpv.loadingStage)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
                .background(hudBackground(), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1))
            }

            // Error banner
            if let error = mpv.errorMessage {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(palette.warning)
                    Text(error)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    if !currentRequest.isLocal, currentRequest.httpProxy == nil,
                       !SystemProxyDetector.bypassesProxy(currentRequest.streamURL),
                       SystemProxyDetector.currentProxyURL()?.lowercased().hasPrefix("socks") == true {
                        Text("检测到 SOCKS 代理。视频正在直连，如需代理请启用 HTTP 或混合端口。")
                            .font(.caption).foregroundStyle(palette.warning)
                    }
                    if let detail = mpv.errorDetail, !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.75))
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    HStack(spacing: 10) {
                        Button("重试") {
                            retryCurrentPlayback()
                        }
                        .buttonStyle(LuminoPrimaryButtonStyle(compact: true))
                        Button("查看日志") {
                            PlaybackLogger.shared.openInFinder()
                        }
                        .buttonStyle(LuminoGlassButtonStyle(compact: true))
                        Button("返回") {
                            exitPlayer()
                        }
                        .buttonStyle(LuminoGlassButtonStyle(compact: true))
                    }
                }
                .padding(24)
                .frame(maxWidth: 480)
                .background(hudBackground(.regular), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 1))
            }

            // Transient OSD toast (volume/seek/speed/anime4k)
            if let osdBanner {
                VStack {
                    Text(osdBanner)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(hudBackground(), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 1))
                        .padding(.top, 78)
                    Spacer()
                }
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
                .allowsHitTesting(false)
            }

            if playbackPhase == .ended && mpv.isAtEOF && mpv.pendingPosition == nil && nextEpisodeCountdown == nil && mpv.errorMessage == nil {
                finishedControls
            } else if showTailPrompt && playbackPhase == .running && activePanel == .none {
                VStack {
                    Spacer()
                    Button("片尾自动接播 · 取消") {
                        skipAutoNext = true
                        showTailPrompt = false
                    }
                    .buttonStyle(LuminoGlassButtonStyle(compact: true))
                    .padding(.bottom, 120)
                }
            }

            // Auto-play next episode prompt
            if let countdown = nextEpisodeCountdown, hasNextEpisode {
                let nextTitle = currentRequest.isLocal
                    ? currentRequest.localPlaylist[episodes.index + 1].deletingPathExtension().lastPathComponent
                    : episodes.items[episodes.index + 1].displayTitle
                VStack {
                    Spacer()
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("将在 \(countdown) 秒后自动播放下一集")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.primary)
                            Text(nextTitle)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        Button("取消") {
                            cancelNextEpisodeCountdown()
                        }
                        .buttonStyle(LuminoGlassButtonStyle(compact: true))
                        Button("立即播放") {
                            cancelNextEpisodeCountdown()
                            playEpisode(at: episodes.index + 1)
                        }
                        .buttonStyle(LuminoPrimaryButtonStyle(compact: true))
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(hudBackground(), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 1))
                    .padding(.bottom, 118)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Floating HUD (Top bar + Bottom SenPlayer-style floating pill bar)
            if isHUDVisible {
                VStack(spacing: 0) {
                    topBar
                    Spacer()
                    bottomControlCapsule
                }
                .transition(.opacity.animation(.easeInOut(duration: 0.22)))
            }

            if isHUDVisible && activePanel == .none && store.preferences.danmaku.enabled &&
                store.preferences.danmaku.onlineMatching == nil && !currentRequest.isRemoteStream &&
                danmakuComments.isEmpty && mpv.errorMessage == nil {
                VStack {
                    danmakuPrivacy.padding(14).frame(maxWidth: 460)
                        .background(hudBackground(.regular), in: RoundedRectangle(cornerRadius: 14))
                    Spacer()
                }.padding(.top, 86)
            }

            // Floating Side Panel (Tracks / Danmaku / Episodes / Stats)
            if activePanel != .none {
                HStack {
                    Spacer()
                    sidePanelView
                        .padding(.top, 72)
                        .padding(.bottom, 116)
                        .padding(.trailing, 20)
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .environment(\.luminoPalette, .dark)
        .preferredColorScheme(.dark)
        .onAppear {
            isPlayerAlive = true
            if let window = mpv.videoHost?.window ?? NSApp.mainWindow {
                isFullscreen = window.styleMask.contains(.fullScreen)
            }
            sessionSpeed = store.preferences.rememberSpeed ? store.preferences.defaultSpeed : 1
            lastSpeed = store.preferences.previousSpeed
            startPlayback(for: currentRequest)
            nowPlaying.start { action in
                guard isPlayerAlive else { return }
                switch action {
                case .play:
                    cancelNextEpisodeCountdown()
                    if mpv.isAtEOF { togglePlayback() } else { mpv.setPaused(false) }
                case .pause:
                    cancelNextEpisodeCountdown()
                    mpv.setPaused(true)
                case .toggle:
                    cancelNextEpisodeCountdown()
                    togglePlayback()
                case .previous: if hasPreviousEpisode { playEpisode(at: episodes.index - 1) }
                case .next: if hasNextEpisode { playEpisode(at: episodes.index + 1) }
                }
                wakeControls()
            }
            updateNowPlaying()
            installKeyboardMonitor()
            wakeControls()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            guard let window = note.object as? NSWindow, window === mpv.videoHost?.window else { return }
            isFullscreen = true
            wakeControls()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            guard let window = note.object as? NSWindow, window === mpv.videoHost?.window else { return }
            isFullscreen = false
            restorePointer()
        }
        .task(id: "\(currentRequest.id)-\(listRetry)") {
            await refreshEpisodes()
        }
        .onChange(of: store.preferences.prefetchNextEpisode) { _, enabled in
            if !enabled { clearPreview() }
        }
        .onChange(of: store.preferences.danmaku.onlineMatching) { _, allowed in
            if allowed != true {
                _ = beginDanmakuOperation()
                isLoadingDanmaku = false
                danmakuCandidates = []
                danmakuStatusText = "联网匹配已关闭，可导入本地弹幕"
            } else if store.preferences.danmaku.enabled && !currentRequest.isRemoteStream && danmakuComments.isEmpty {
                startDanmakuSearch(keyword: danmakuSearchQuery, autoLoadBest: true)
            }
        }
        .onChange(of: store.preferences.danmaku.enabled) { _, enabled in
            if !enabled && isLoadingDanmaku {
                _ = beginDanmakuOperation()
                isLoadingDanmaku = false
                danmakuStatusText = "弹幕已关闭"
            }
            if enabled && !isLoadingDanmaku && danmakuComments.isEmpty && !currentRequest.isRemoteStream {
                startDanmakuSearch(keyword: danmakuSearchQuery, autoLoadBest: true)
            }
        }
        .onChange(of: activePanel) { _, panel in
            if panel != .episodes { episodeFilter = "" }
            wakeControls()
            mpv.setStatsPanelVisible(panel == .stats)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            if (note.object as? NSWindow) === mpv.videoHost?.window { restorePointer() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if (note.object as? NSWindow) === mpv.videoHost?.window { wakeControls() }
        }
        .onChange(of: episodes) { _, _ in updateNowPlaying() }
        .onChange(of: mpv.isBuffering) { _, _ in updateNowPlaying() }
        .onChange(of: mpv.isPaused) { _, paused in
            wakeControls()
            updateNowPlaying()
            if paused, mpv.hasLoadedFile, playbackPhase == .running, retryCheckpoint == nil {
                let dur = (mpv.duration > 0 ? mpv.duration : currentRequest.durationHint)
                recordSessionConfirmedPosition(position: mpv.timePos, duration: dur)
                if dur > 5 {
                    store.recordProgress(request: currentRequest, position: mpv.timePos, duration: dur, flushToDisk: true)
                }
            }
        }
        .onChange(of: isHUDVisible) { _, visible in
            if visible { restorePointer() }
            if store.preferences.liftSubtitleForHUD {
                mpv.setSubtitleLifted(visible, animated: true)
            }
        }
        .onChange(of: store.preferences.liftSubtitleForHUD) { _, enabled in
            mpv.setSubtitleLifted(enabled && isHUDVisible, animated: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: AppStore.checkpointPlayback)) { _ in
            guard isPlayerAlive, playbackPhase == .running else { return }
            let duration = (mpv.duration > 0 ? mpv.duration : currentRequest.durationHint)
            if duration > 5 {
                store.recordProgress(request: currentRequest, position: confirmedPosition, duration: duration)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AppStore.finishingPlayback)) { _ in
            guard isPlayerAlive else { return }
            isPlayerAlive = false
            restorePointer()
            nowPlaying.stop()
            clearPreview()
            episodeLoadTask?.cancel()
            cancelNextEpisodeCountdown()
            flushPreferenceSaveIfNeeded()
            closeCurrentPlaybackSession(markPlayed: false, refreshHome: false, checkpointed: true)
            mpv.shutdown()
        }
        .onDisappear {
            isPlayerAlive = false
            restorePointer()
            nowPlaying.stop()
            clearPreview()
            episodeLoadVersion += 1
            episodeLoadTask?.cancel()
            episodeLoadTask = nil
            proxySlowMonitorTask?.cancel()
            proxySlowMonitorTask = nil
            danmakuRequestId += 1
            danmakuTask?.cancel()
            danmakuTask = nil
            hideControlsTask?.cancel()
            osdTask?.cancel()
            removeKeyboardMonitor()
            flushPreferenceSaveIfNeeded()
            cancelNextEpisodeCountdown()
            closeCurrentPlaybackSession(markPlayed: false, refreshHome: true)
            mpv.shutdown()
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                exitPlayer()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .bold))
                    Text("返回")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 13)
                .padding(.vertical, 7)
                .background(hudBackground(), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 1))
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                Text(currentRequest.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    if isEffectivelyLive {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 6, height: 6)
                            Text("直播")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.red.opacity(0.32)))
                    }
                    if mpv.stats.videoHeight > 0 {
                        let resText = mpv.stats.videoHeight >= 2100 ? "4K" : "\(mpv.stats.videoHeight)P"
                        badgePill(resText, accent: true)
                    }
                    if !mpv.stats.hwdecCurrent.isEmpty && mpv.stats.hwdecCurrent != "no" {
                        badgePill("硬解 \(mpv.stats.hwdecCurrent)", accent: false)
                    }
                    if currentRequest.embyItem != nil && currentRequest.httpProxy != nil {
                        badgePill(currentRequest.hasFallenBackToProxy ? "代理回落" : "代理", accent: false)
                    }
                    if mpv.anime4KMode != .off {
                        badgePill(mpv.anime4KMode.badgeLabel, accent: true)
                    }
                    if store.preferences.danmaku.enabled && !danmakuComments.isEmpty {
                        badgePill("弹幕 \(danmakuComments.count)", accent: false)
                    }
                }
            }

            Spacer()

            HStack(spacing: 8) {
                // Real-time Upscaling frosted glass pill + dark glass popover
                Button {
                    showAnime4KPopover.toggle()
                    wakeControls()
                } label: {
                    topIconChip(
                        icon: "wand.and.stars",
                        label: mpv.anime4KMode.chipLabel,
                        panelOpen: showAnime4KPopover,
                        enabledDot: mpv.anime4KMode != .off
                    )
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showAnime4KPopover, arrowEdge: .bottom) {
                    anime4KPopoverContent
                }

                // Danmaku panel button
                Button {
                    togglePanel(.danmaku)
                } label: {
                    topIconChip(
                        icon: store.preferences.danmaku.enabled ? "captions.bubble.fill" : "captions.bubble",
                        label: "弹幕",
                        panelOpen: activePanel == .danmaku,
                        enabledDot: store.preferences.danmaku.enabled && !danmakuComments.isEmpty
                    )
                }
                .buttonStyle(.plain)

                // Audio & Subtitle panel button
                Button {
                    togglePanel(.tracks)
                } label: {
                    topIconChip(
                        icon: "text.bubble",
                        label: "音轨/字幕",
                        panelOpen: activePanel == .tracks,
                        enabledDot: mpv.currentSubtitleId > 0
                    )
                }
                .buttonStyle(.plain)

                // Episodes drawer
                if canBrowseEpisodes {
                    Button {
                        togglePanel(.episodes)
                    } label: {
                        topIconChip(icon: "list.bullet.rectangle", label: "选集", panelOpen: activePanel == .episodes)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("快速选集").help("快速选集 (E)")
                }

                // Media stats
                Button {
                    togglePanel(.stats)
                } label: {
                    topIconChip(icon: "gauge.with.dots.needle.67percent", label: nil, panelOpen: activePanel == .stats)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("实时播放统计").help("实时播放统计")
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, isFullscreen ? 20 : 38)
        .padding(.bottom, 22)
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.76), Color.black.opacity(0.28), Color.clear],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private func badgePill(_ text: String, accent: Bool) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(accent ? Color.white : .white.opacity(0.78))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
                Capsule().fill(accent ? Color.white.opacity(0.22) : Color.white.opacity(0.11))
            )
    }

    private func topIconChip(icon: String, label: String?, panelOpen: Bool, enabledDot: Bool = false) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .semibold))
            if let label {
                Text(label)
                    .font(.system(size: 12, weight: .semibold))
            }
            if enabledDot && !panelOpen {
                Circle()
                    .fill(palette.success)
                    .frame(width: 6, height: 6)
            }
        }
        .foregroundStyle(panelOpen ? Color.black : .white.opacity(0.94))
        .padding(.horizontal, label == nil ? 10 : 12)
        .padding(.vertical, 7)
        .background {
            if panelOpen {
                Capsule().fill(Color.white.opacity(0.95))
            } else {
                Capsule()
                    .fill(hudBackground())
                    .overlay(Capsule().fill(Color.black.opacity(0.34)))
            }
        }
        .overlay(
            Capsule().strokeBorder(
                panelOpen ? Color.clear : Color.white.opacity(enabledDot ? 0.30 : 0.16),
                lineWidth: 0.75
            )
        )
        .shadow(color: .black.opacity(0.30), radius: 8, x: 0, y: 2)
    }

    private var isEffectivelyLive: Bool {
        currentRequest.isLive
            || (currentRequest.isRemoteStream && (mpv.hasLoadedFile || mpv.isAtEOF) && !mpv.isSeekable && mpv.duration <= 0 && currentRequest.durationHint <= 0)
    }

    private var canSeek: Bool {
        mpv.hasLoadedFile && !isEffectivelyLive && (!currentRequest.isRemoteStream || mpv.isSeekable)
    }

    private var anime4KPopoverContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("实时画质超分辨率")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.65))
                .padding(.horizontal, 8)
                .padding(.bottom, 2)

            ForEach(Anime4KMode.allCases) { mode in
                let selected = mpv.anime4KMode == mode
                Button {
                    store.preferences.anime4KMode = mode
                    store.saveToDisk()
                    mpv.setAnime4KMode(mode)
                    showAnime4KPopover = false
                    showOSD("画质超分：\(mode.title)")
                } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mode.title)
                                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                                .foregroundStyle(.white)
                            Text(anime4KDescription(mode))
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                        Spacer()
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.white)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(selected ? Color.white.opacity(0.16) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .frame(width: 276)
        .preferredColorScheme(.dark)
    }

    private func anime4KDescription(_ mode: Anime4KMode) -> String {
        switch mode {
        case .off: return "原生输出，最低功耗"
        case .realVideo: return "高质量采样 + 自适应微锐化，适合真人实拍（无油画感）"
        case .performance: return "轻量 CNN 锐化放大，适合 1080P 番剧/动画"
        case .quality: return "高阶 CNN 还原，动画线条更清晰锐利"
        }
    }

    // MARK: - Bottom Control Capsule

    private var bottomControlCapsule: some View {
        VStack(spacing: 10) {
            // Precision scrub bar (or live indicator bar for live streams)
            if isEffectivelyLive {
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Color.red.opacity(0.65), Color.red.opacity(0.95)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(height: 4)
                    .padding(.vertical, 7)
            } else if mpv.hasLoadedFile && mpv.duration <= 0 && currentRequest.durationHint <= 0 {
                Capsule().fill(.white.opacity(0.22)).frame(height: 4).padding(.vertical, 7)
            } else {
                GeometryReader { geo in
                    let total = max(1, mpv.duration > 0 ? mpv.duration : currentRequest.durationHint)
                    let shownTime = isScrubbing ? scrubTime : (mpv.pendingPosition ?? mpv.timePos)
                    let ratio = min(1.0, max(0.0, shownTime / total))

                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.22))
                            .frame(height: isScrubbing ? 6.5 : 4.5)

                        Capsule()
                            .fill(Color.white)
                            .frame(width: max(0, geo.size.width * ratio), height: isScrubbing ? 6.5 : 4.5)

                        Circle()
                            .fill(.white)
                            .frame(width: isScrubbing ? 14 : 10, height: isScrubbing ? 14 : 10)
                            .shadow(color: .black.opacity(0.45), radius: 4)
                            .offset(x: max(0, min(geo.size.width - 12, geo.size.width * ratio - 6)))
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                cancelNextEpisodeCountdown()
                                wakeControls()
                                isScrubbing = true
                                let frac = min(1.0, max(0.0, value.location.x / max(1, geo.size.width)))
                                scrubTime = frac * total
                            }
                            .onEnded { value in
                                cancelNextEpisodeCountdown()
                                let frac = min(1.0, max(0.0, value.location.x / max(1, geo.size.width)))
                                let target = frac * total
                                isScrubbing = false
                                mpv.seek(to: target, exact: true)
                                showOSD("正在定位至 \(formatTime(target))")
                            }
                    )
                }
                .frame(height: 18)
                .allowsHitTesting(canSeek)
            }

            HStack(spacing: 14) {
                // Playback cluster
                HStack(spacing: 10) {
                    if canBrowseEpisodes {
                        Button {
                            playEpisode(at: episodes.index - 1)
                        } label: {
                            Image(systemName: "backward.end.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(.white.opacity(0.9))
                                .frame(width: 28, height: 32)
                                .contentShape(Rectangle())
                        }
                        .episodeButtonStyle("previous")
                        .disabled(!hasPreviousEpisode || switchingEpisode)
                        .opacity(hasPreviousEpisode ? 1 : 0.38)
                        .accessibilityLabel("上一集")
                        .help("上一集")
                    }

                    if canSeek {
                        Button {
                            cancelNextEpisodeCountdown()
                            mpv.seekRelative(-10)
                            showOSD("快退 10 秒")
                        } label: {
                            Image(systemName: "gobackward.10")
                                .font(.system(size: 16))
                                .foregroundStyle(.white.opacity(0.88))
                        }
                        .accessibilityLabel("快退十秒")
                        .buttonStyle(.plain)
                    }

                    Button {
                        cancelNextEpisodeCountdown()
                        togglePlayback()
                    } label: {
                        Image(systemName: mpv.isPaused ? "play.fill" : "pause.fill")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 36, height: 36)
                            .background(Color.white.opacity(0.96), in: Circle())
                            .shadow(color: .black.opacity(0.35), radius: 8)
                    }
                    .accessibilityLabel(mpv.isPaused ? "播放" : "暂停")
                    .buttonStyle(.plain)

                    if canSeek {
                        Button {
                            cancelNextEpisodeCountdown()
                            mpv.seekRelative(10)
                            showOSD("快进 10 秒")
                        } label: {
                            Image(systemName: "goforward.10")
                                .font(.system(size: 16))
                                .foregroundStyle(.white.opacity(0.88))
                        }
                        .accessibilityLabel("快进十秒")
                        .buttonStyle(.plain)
                    }

                    if canBrowseEpisodes {
                        Button {
                            playEpisode(at: episodes.index + 1)
                        } label: {
                            Image(systemName: "forward.end.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(.white.opacity(0.9))
                                .frame(width: 28, height: 32)
                                .contentShape(Rectangle())
                        }
                        .episodeButtonStyle("next")
                        .disabled(!hasNextEpisode || switchingEpisode)
                        .opacity(hasNextEpisode ? 1 : 0.38)
                        .accessibilityLabel("下一集")
                        .help("下一集")
                    }
                }

                // Timestamp or Live indicator
                if isEffectivelyLive {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 7, height: 7)
                        Text(playbackPhase == .ended ? "已结束" : "直播中")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                    }
                } else {
                    let shown = isScrubbing ? scrubTime : (mpv.pendingPosition ?? mpv.timePos)
                    let dur = mpv.duration > 0 ? mpv.duration : currentRequest.durationHint
                    Text(dur > 0 ? "\(formatTime(shown)) / \(formatTime(dur))" : formatTime(shown))
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.88))
                }

                Spacer()

                // Right cluster: quick danmaku toggle, volume, speed, aspect, fullscreen
                HStack(spacing: 12) {
                    Button {
                        store.preferences.danmaku.enabled.toggle()
                        store.saveToDisk()
                        showOSD(store.preferences.danmaku.enabled ? "弹幕已开启" : "弹幕已关闭")
                    } label: {
                        Image(systemName: store.preferences.danmaku.enabled ? "text.bubble.fill" : "text.bubble")
                            .font(.system(size: 14))
                            .foregroundStyle(store.preferences.danmaku.enabled ? palette.primary : .white.opacity(0.65))
                            .frame(width: 22, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(store.preferences.danmaku.enabled ? "关闭弹幕" : "开启弹幕")
                    .help(store.preferences.speedShortcuts ? "开关弹幕" : "开关弹幕 (D)")

                    // Volume
                    HStack(spacing: 6) {
                        Button {
                            mpv.toggleMute()
                        } label: {
                            Image(systemName: mpv.isMuted || mpv.volume <= 0 ? "speaker.slash.fill" : (mpv.volume < 50 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"))
                                .font(.system(size: 14))
                                .foregroundStyle(.white.opacity(0.9))
                                .frame(width: 20, height: 24)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(mpv.isMuted ? "取消静音" : "静音")
                        .buttonStyle(.plain)

                        Slider(
                            value: Binding(
                                get: { mpv.isMuted ? 0 : mpv.volume },
                                set: { val in
                                    mpv.setVolume(val)
                                    store.preferences.defaultVolume = val
                                    schedulePreferenceSave()
                                }
                            ),
                            in: 0...150
                        )
                        .tint(palette.primary)
                        .frame(width: 78)
                        .accessibilityLabel("音量")
                    }

                    // Playback speed (fixed-width pill & fixed 2-decimal readout so adjacent volume never shifts)
                    Button {
                        showSpeedPopover.toggle()
                        wakeControls()
                    } label: {
                        Text(PlaybackSpeedScale.fixedLabel(sessionSpeed))
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .lineLimit(1)
                            .foregroundStyle(.white.opacity(0.94))
                            .frame(width: 56, height: 24)
                            .background(
                                Color.white.opacity(abs(sessionSpeed - 1.0) > 0.001 ? 0.24 : 0.12),
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("播放速度").help("播放速度")
                    .popover(isPresented: $showSpeedPopover, arrowEdge: .top) {
                        speedMenu
                    }

                    // Aspect mode
                    Button {
                        showAspectPopover.toggle()
                        wakeControls()
                    } label: {
                        Image(systemName: "aspectratio")
                            .font(.system(size: 14))
                            .foregroundStyle(.white.opacity(mpv.aspectMode == .auto ? 0.88 : 1.0))
                            .frame(width: 26, height: 24)
                            .background(mpv.aspectMode == .auto ? Color.clear : Color.white.opacity(0.20), in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("画面比例").help("画面比例")
                    .popover(isPresented: $showAspectPopover, arrowEdge: .top) {
                        VStack(spacing: 4) {
                            ForEach(VideoAspectMode.allCases) { mode in
                                let selected = mpv.aspectMode == mode
                                Button {
                                    mpv.setAspectMode(mode)
                                    showAspectPopover = false
                                    showOSD("画面比例：\(mode.label)")
                                } label: {
                                    HStack {
                                        Text(mode.label)
                                            .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                                        Spacer()
                                        if selected { Image(systemName: "checkmark") }
                                    }
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(selected ? Color.white.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(8)
                        .frame(width: 136)
                        .preferredColorScheme(.dark)
                    }

                    // Fullscreen
                    Button {
                        toggleFullscreen()
                    } label: {
                        Image(systemName: isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("切换全屏").help("切换全屏 (F)")
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(hudBackground())
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.black.opacity(0.36))
                )
        }
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.55), radius: 22, x: 0, y: 10)
        .padding(.horizontal, 24)
        .padding(.bottom, 22)
    }

    // MARK: - Floating Side Panels

    private var sidePanelView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(panelTitle)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { activePanel = .none }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(6)
                        .background(Color.white.opacity(0.1), in: Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Divider().overlay(Color.white.opacity(0.12))

            if activePanel == .episodes {
                if currentRequest.isLocal {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(currentRequest.localPlaylist.indices, id: \.self) { idx in
                                    Button { playEpisode(at: idx) } label: {
                                        HStack {
                                            Text("#\(idx + 1)")
                                            Text(currentRequest.localPlaylist[idx].deletingPathExtension().lastPathComponent)
                                                .lineLimit(2)
                                            Spacer()
                                        }
                                        .padding(10)
                                        .background(.white.opacity(idx == episodes.index ? 0.2 : 0.06), in: RoundedRectangle(cornerRadius: 10))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .id(idx)
                                }
                            }.padding()
                        }.onAppear { proxy.scrollTo(episodes.index, anchor: .center) }
                    }
                } else if episodes.items.count <= 1 {
                    VStack(spacing: 12) {
                        if episodeListStatus == nil { ProgressView().tint(.white) }
                        Text(episodeListStatus ?? "正在读取剧集…")
                            .foregroundStyle(.white.opacity(0.85))
                        Button("重新加载") { listRetry += 1 }
                            .buttonStyle(LuminoGlassButtonStyle(compact: true))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    episodesPanelScrollView
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch activePanel {
                        case .tracks:
                            tracksPanelContent
                        case .danmaku:
                            danmakuPanelContent
                        case .stats:
                            statsPanelContent
                        case .episodes, .none:
                            EmptyView()
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(width: 340)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(hudBackground(.regular))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.black.opacity(0.42))
                )
        }
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.55), radius: 24, x: 0, y: 10)
    }

    private var panelTitle: String {
        switch activePanel {
        case .tracks: return "音轨与字幕"
        case .danmaku: return "弹幕控制与匹配"
        case .episodes:
            if currentRequest.isLocal { return "播放列表 (\(currentRequest.localPlaylist.count))" }
            return episodes.items.count <= 1 ? "剧集选集" : "剧集选集 (\(episodes.items.count))"
        case .stats: return "实时播放统计"
        case .none: return ""
        }
    }

    private var tracksPanelContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("音频轨道")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.65))
                if mpv.audioTracks.isEmpty {
                    Text("未检测到音频轨道")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.5))
                } else {
                    ForEach(mpv.audioTracks) { track in
                        trackRow(title: track.displayName, selected: track.id == mpv.currentAudioId) {
                            mpv.selectAudioTrack(track.id)
                            showOSD("音轨：\(track.displayName)")
                        }
                    }
                }
            }

            Divider().overlay(Color.white.opacity(0.12))

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("字幕轨道")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.65))
                    Spacer()
                    Button("导入本地字幕") {
                        pickExternalSubtitle()
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.primary)
                    .buttonStyle(.plain)
                }

                trackRow(title: "关闭字幕", selected: mpv.currentSubtitleId <= 0) {
                    mpv.selectSubtitleTrack(nil)
                    showOSD("已关闭字幕")
                }

                ForEach(mpv.subtitleTracks) { track in
                    trackRow(title: track.displayName, selected: track.id == mpv.currentSubtitleId) {
                        mpv.selectSubtitleTrack(track.id)
                        showOSD("字幕：\(track.displayName)")
                    }
                }

                // Subtitle font & quick preferences inside player
                VStack(alignment: .leading, spacing: 10) {
                    Divider().overlay(Color.white.opacity(0.12))

                    HStack {
                        Text("字幕字体")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.white.opacity(0.85))
                        Spacer()
                        Picker("", selection: $store.preferences.subtitleFontName) {
                            ForEach(FontCatalog.availableOptions) { opt in
                                Text(opt.displayName).tag(opt.familyName)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 176)
                    }

                    sliderRow(title: "字幕大小", valueText: "\(Int(store.preferences.subtitleFontSize))") {
                        Slider(value: $store.preferences.subtitleFontSize, in: 24...72, step: 1)
                            .tint(.white)
                    }

                    Toggle("强制覆盖 ASS 特效字体", isOn: $store.preferences.overrideASSSubtitleFont)
                        .toggleStyle(.switch)
                        .tint(palette.success)
                        .font(.system(size: 12.5))

                    Toggle("自动开启字幕", isOn: $store.preferences.autoSelectSubtitle)
                        .toggleStyle(.switch)
                        .tint(palette.success)
                        .font(.system(size: 12.5))

                    Toggle("控制栏显现时上移字幕", isOn: $store.preferences.liftSubtitleForHUD)
                        .toggleStyle(.switch)
                        .tint(palette.success)
                        .font(.system(size: 12.5))
                }
                .padding(.top, 4)
                .onChange(of: store.preferences.subtitleFontName) { _, _ in applySubtitlePreferences() }
                .onChange(of: store.preferences.subtitleFontSize) { _, _ in applySubtitlePreferences() }
                .onChange(of: store.preferences.overrideASSSubtitleFont) { _, _ in applySubtitlePreferences() }
                .onChange(of: store.preferences.autoSelectSubtitle) { _, _ in store.saveToDisk() }
                .onChange(of: store.preferences.liftSubtitleForHUD) { _, _ in store.saveToDisk() }

                // Subtitle delay adjustment
                HStack {
                    Text("字幕延迟")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.8))
                    Spacer()
                    Button("-0.2s") { mpv.setSubtitleDelay(mpv.subtitleDelay - 0.2) }
                        .buttonStyle(LuminoGlassButtonStyle(compact: true))
                    Text(String(format: "%+.1fs", mpv.subtitleDelay))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.white)
                        .frame(width: 48)
                    Button("+0.2s") { mpv.setSubtitleDelay(mpv.subtitleDelay + 0.2) }
                        .buttonStyle(LuminoGlassButtonStyle(compact: true))
                }
                .padding(.top, 6)
            }
        }
    }

    private func trackRow(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? palette.primary : .white.opacity(0.9))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer()
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(palette.primary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? palette.primary.opacity(0.18) : Color.white.opacity(0.06))
            )
        }
        .buttonStyle(.plain)
    }

    private var danmakuPanelContent: some View {
        let dmBinding = $store.preferences.danmaku
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Toggle("开启弹幕显示", isOn: dmBinding.enabled)
                    .toggleStyle(.switch)
                    .tint(palette.success)
                    .onChange(of: store.preferences.danmaku.enabled) { _, _ in store.saveToDisk() }
            }

            danmakuPrivacy

            // Status card
            HStack(spacing: 8) {
                if isLoadingDanmaku {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: danmakuComments.isEmpty ? "info.circle" : "checkmark.circle.fill")
                        .foregroundStyle(danmakuComments.isEmpty ? palette.warning : palette.success)
                }
                Text(danmakuStatusText)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                Button("导入文件") {
                    pickLocalDanmakuFile()
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.primary)
                .buttonStyle(.plain)
            }
            .padding(10)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))

            if store.preferences.danmaku.onlineMatching == true {
                // Manual search
                VStack(alignment: .leading, spacing: 8) {
                    Text("手动搜索 / 切换弹幕源")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.65))
                    HStack(spacing: 8) {
                        TextField("输入片名关键词...", text: $danmakuSearchQuery)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                startDanmakuSearch(keyword: danmakuSearchQuery, autoLoadBest: false)
                            }
                        Button("搜索") {
                            startDanmakuSearch(keyword: danmakuSearchQuery, autoLoadBest: false)
                        }
                        .buttonStyle(LuminoPrimaryButtonStyle(compact: true))
                    }

                    // Paste Bilibili URL
                    HStack(spacing: 8) {
                        TextField("或粘贴 B站 BV/ep 链接...", text: $danmakuBiliURLInput)
                            .textFieldStyle(.roundedBorder)
                        Button("解析") {
                            let urlStr = danmakuBiliURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !urlStr.isEmpty else { return }
                            startLoadFromBilibiliLink(urlStr)
                        }
                        .buttonStyle(LuminoGlassButtonStyle(compact: true))
                    }

                    if !danmakuCandidates.isEmpty {
                        VStack(spacing: 6) {
                            ForEach(danmakuCandidates.prefix(8)) { cand in
                                Button {
                                    startSelectDanmakuCandidate(cand)
                                } label: {
                                    HStack(spacing: 8) {
                                        Text(cand.platformLabel)
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(palette.onPrimary)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(palette.primary, in: Capsule())
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(cand.title)
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(.white)
                                                .lineLimit(1)
                                            Text(cand.subtitle)
                                                .font(.system(size: 11))
                                                .foregroundStyle(.white.opacity(0.65))
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        if selectedCandidateId == cand.id {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(palette.primary)
                                        }
                                    }
                                    .padding(8)
                                    .background(Color.white.opacity(selectedCandidateId == cand.id ? 0.14 : 0.06), in: RoundedRectangle(cornerRadius: 9))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            Divider().overlay(Color.white.opacity(0.12))

                // Visual tuning
            VStack(alignment: .leading, spacing: 10) {
                Text("显示调节")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.65))

                HStack {
                    Text("弹幕字体")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.85))
                    Spacer()
                    Picker("", selection: dmBinding.fontName) {
                        ForEach(FontCatalog.availableOptions) { opt in
                            Text(opt.displayName).tag(opt.familyName)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 176)
                }

                HStack {
                    Text("弹幕字重")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.85))
                    Spacer()
                    Picker("", selection: dmBinding.fontWeight) {
                        ForEach(DanmakuFontWeight.allCases) { w in
                            Text(w.title).tag(w)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 176)
                }

                sliderRow(title: "不透明度", valueText: "\(Int(store.preferences.danmaku.opacity * 100))%") {
                    Slider(value: dmBinding.opacity, in: 0.2...1.0)
                        .tint(palette.primary)
                }
                sliderRow(title: "字体大小", valueText: "\(Int(store.preferences.danmaku.fontSize)) px") {
                    Slider(value: dmBinding.fontSize, in: 14...36, step: 1)
                        .tint(palette.primary)
                }
                sliderRow(title: "滚动时长", valueText: String(format: "%.0f 秒", store.preferences.danmaku.duration)) {
                    Slider(value: dmBinding.duration, in: 4...16, step: 1)
                        .tint(palette.primary)
                }

                HStack {
                    Text("显示区域")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.85))
                    Spacer()
                    Picker("", selection: dmBinding.area) {
                        ForEach(DanmakuArea.allCases) { area in
                            Text(area.title).tag(area)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 126)
                }

                HStack {
                    Text("时间偏移")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.85))
                    Spacer()
                    Button("-1s") { store.preferences.danmaku.timeOffset -= 1 }
                        .buttonStyle(LuminoGlassButtonStyle(compact: true))
                    Text(String(format: "%+.1fs", store.preferences.danmaku.timeOffset))
                        .font(.system(size: 12, design: .monospaced))
                        .frame(width: 48)
                    Button("+1s") { store.preferences.danmaku.timeOffset += 1 }
                        .buttonStyle(LuminoGlassButtonStyle(compact: true))
                }

                HStack(spacing: 12) {
                    Toggle("滚动", isOn: dmBinding.allowScroll).toggleStyle(.checkbox)
                    Toggle("顶部", isOn: dmBinding.allowTop).toggleStyle(.checkbox)
                    Toggle("底部", isOn: dmBinding.allowBottom).toggleStyle(.checkbox)
                }
                .font(.system(size: 12))
            }
            .onChange(of: store.preferences.danmaku) { _, _ in
                store.saveToDisk()
            }
        }
    }

    private func sliderRow<Content: View>(title: String, valueText: String, @ViewBuilder slider: () -> Content) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                Text(valueText)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.75))
            }
            slider()
        }
    }

    private var episodesPanelScrollView: some View {
        let playlist = episodes.items
        let query = episodeFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = query.isEmpty ? playlist : EpisodeNavigator.filter(playlist, query: query, limit: playlist.count).matches
        return VStack(spacing: 4) {
            TextField("输入集数或名称，回车播放", text: $episodeFilter)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 16).padding(.top, 10)
                .onSubmit {
                    guard !query.isEmpty, let first = matches.first,
                          let index = playlist.firstIndex(where: { $0.id == first.id }) else { return }
                    playEpisode(at: index)
                }
            if matches.isEmpty { Text("没有匹配的剧集").foregroundStyle(.secondary).padding() }
            episodeRows(matches)
        }
        .onDisappear { episodeFilter = "" }
    }

    private func episodeRows(_ matches: [EmbyMediaItem]) -> some View {
        let filtered = !episodeFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(Array(matches.enumerated()), id: \.element.id) { idx, ep in
                        let isCurrent = ep.id == currentRequest.embyItem?.id
                        Button {
                            if let index = episodes.items.firstIndex(where: { $0.id == ep.id }) {
                                playEpisode(at: index)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Text(ep.episodeCode ?? "#\((filtered ? episodes.items.firstIndex { $0.id == ep.id } ?? idx : idx) + 1)")
                                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(isCurrent ? palette.onPrimary : palette.primary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(isCurrent ? palette.primary : palette.primary.opacity(0.16), in: RoundedRectangle(cornerRadius: 7))

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ep.name)
                                        .font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    if ep.durationSeconds > 0 {
                                        Text(formatTime(ep.durationSeconds))
                                            .font(.system(size: 11))
                                            .foregroundStyle(.white.opacity(0.55))
                                    }
                                }
                                Spacer()
                                if isCurrent {
                                    Image(systemName: "waveform")
                                        .foregroundStyle(palette.primary)
                                }
                            }
                            .padding(10)
                            .frame(height: 52)
                            .background(Color.white.opacity(isCurrent ? 0.14 : 0.06), in: RoundedRectangle(cornerRadius: 11))
                            .contentShape(RoundedRectangle(cornerRadius: 11))
                        }
                        .episodeButtonStyle("row.\(idx)")
                        .id(ep.id)
                    }
                }
                .padding(16)
            }
            .onAppear {
                if let id = currentRequest.embyItem?.id { proxy.scrollTo(id, anchor: .center) }
            }
            .onChange(of: episodeFilter) { _, _ in
                if let id = filtered ? matches.first?.id : currentRequest.embyItem?.id {
                    proxy.scrollTo(id, anchor: filtered ? .top : .center)
                }
            }
            .onChange(of: episodes.index) { _, index in
                guard episodes.items.indices.contains(index) else { return }
                let id = episodes.items[index].id
                if matches.contains(where: { $0.id == id }) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private var statsPanelContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            statRow("渲染引擎", mpv.stats.rendererLabel)
            statRow("动态范围", mpv.stats.dynamicRangeLabel)
            if !mpv.stats.colorOutputMode.isEmpty {
                statRow("色彩输出", mpv.stats.colorOutputMode)
            }
            statRow("视频分辨率", mpv.stats.videoWidth > 0 ? "\(mpv.stats.videoWidth) × \(mpv.stats.videoHeight)" : "-")
            statRow("视频编码", mpv.stats.videoCodec.isEmpty ? "-" : mpv.stats.videoCodec)
            statRow("硬件解码", mpv.stats.hwdecCurrent.isEmpty ? "软件解码" : mpv.stats.hwdecCurrent)
            statRow("帧率", mpv.stats.fps > 0 ? String(format: "%.2f fps", mpv.stats.fps) : "-")
            statRow("视频码率", mpv.stats.videoBitrateMbps > 0 ? String(format: "%.2f Mbps", mpv.stats.videoBitrateMbps) : "-")
            statRow("音频编码", mpv.stats.audioCodec.isEmpty ? "-" : mpv.stats.audioCodec)
            statRow("丢帧计数", "\(mpv.stats.droppedFrames)")
            statRow("缓冲速率", mpv.stats.cacheSpeedKBps > 0 ? String(format: "%.1f MB/s", mpv.stats.cacheSpeedKBps / 1024.0) : "-")
            if !currentRequest.isLocal {
                statRow("连接通道", currentRequest.httpProxy != nil ? (currentRequest.hasFallenBackToProxy ? "系统代理（自动回落）" : "系统代理") : "直连")
            }
            statRow("实时超分", mpv.anime4KMode.title)
            statRow("弹幕数量", "\(danmakuComments.count) 条")
        }
    }

    private func statRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12.5))
                .foregroundStyle(.white.opacity(0.65))
            Spacer()
            Text(value)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
        }
        .padding(.vertical, 3)
    }

    // MARK: - Playback & Danmaku Lifecycle (Session-attributed — P1-02/03/04/07/12/13/14, P2-05/06)

    private var finishedControls: some View {
        VStack(spacing: 16) {
            Text(switchingEpisode ? "正在切集…" : (isEffectivelyLive ? "直播已结束" : "播放结束")).font(.headline)
            HStack(spacing: 12) {
                Button("返回") { exitPlayer() }
                Button(isEffectivelyLive ? "重新连接" : "重播") {
                    episodeLoadVersion += 1
                    episodeLoadTask?.cancel()
                    switchingEpisode = false
                    clearPreview()
                    skipAutoNext = false
                    if isEffectivelyLive || mpv.fileUnloadedAtEOF {
                        retryCurrentPlayback(fromStart: true)
                    } else if mpv.isAtEOF {
                        mpv.seek(to: 0, replay: true)
                    }
                }
                if canBrowseEpisodes { Button("选集") { togglePanel(.episodes) } }
                if hasNextEpisode {
                    Button("下一集") { playEpisode(at: episodes.index + 1) }
                        .disabled(switchingEpisode)
                }
            }
            .buttonStyle(LuminoGlassButtonStyle(compact: true))
        }
        .padding(24)
        .background(hudBackground(), in: RoundedRectangle(cornerRadius: 18))
    }

    @MainActor
    private func refreshEpisodes() async {
        let req = currentRequest
        guard episodes.items.count <= 1, let item = req.embyItem, item.type == "Episode" else { return }
        guard let server = req.server else {
            episodeListStatus = "缺少媒体服务器信息"
            return
        }
        episodeListStatus = nil
        let began = CACurrentMediaTime()
        let retry = listRetry
        PlaybackLogger.shared.record(level: "info", category: "episodes", message: "loading retry=\(retry)")
        do {
            let list = try await EmbyClient.shared.playbackEpisodes(server: server, item: item)
            guard !Task.isCancelled, retry == listRetry, isPlayerAlive, currentRequest.id == req.id else { return }
            guard let index = list.firstIndex(where: { $0.id == item.id }) else {
                episodeListStatus = "列表中未找到当前集"
                return
            }
            episodes = EpisodeQueue(items: list, index: index)
            PlaybackLogger.shared.record(level: "info", category: "episodes",
                message: "ready count=\(episodes.items.count) previous=\(hasPreviousEpisode) next=\(hasNextEpisode) ms=\(Int((CACurrentMediaTime() - began) * 1000))")
            if list.count == 1 { episodeListStatus = "本季仅有一集" }
            if playbackPhase == .ended && mpv.isAtEOF { autoAdvance(activeSessionId) }
        } catch {
            guard !Task.isCancelled, retry == listRetry, isPlayerAlive, currentRequest.id == req.id else { return }
            let reason: String
            switch error {
            case URLError.timedOut: reason = "剧集列表请求超时"
            case EmbyClientError.unauthorized: reason = "请重新登录媒体服务器"
            case EmbyClientError.httpError(let code, _): reason = "剧集接口返回 HTTP \(code)"
            case EmbyClientError.decodingError: reason = "未找到当前集的剧集列表"
            default: reason = "剧集列表加载失败"
            }
            episodeListStatus = reason
            PlaybackLogger.shared.record(level: "warn", category: "episodes",
                message: "\(reason) ms=\(Int((CACurrentMediaTime() - began) * 1000))")
        }
    }

    private func effectiveStartPosition(for item: EmbyMediaItem, server: EmbyServer) -> Double {
        let key = EmbyResumePolicy.sessionKey(serverId: server.id, itemId: item.id)
        let hid = "emby:\(server.id.uuidString):\(item.id)"
        let localHist = store.history.first(where: { $0.id == hid })
        return EmbyResumePolicy.effectiveStartPosition(
            explicitStart: nil,
            sessionConfirmedPosition: sessionProgress[key],
            item: item,
            localHistoryEntry: localHist
        )
    }

    private func recordSessionConfirmedPosition(position: Double, duration: Double, completed: Bool = false) {
        guard let server = currentRequest.server, let item = currentRequest.embyItem else { return }
        let key = EmbyResumePolicy.sessionKey(serverId: server.id, itemId: item.id)
        if completed || WatchHistoryEntry.completed(position: position, duration: duration) {
            sessionProgress[key] = 0
        } else if position.isFinite && position >= 0 {
            sessionProgress[key] = position
        }
    }

    private func clearPreview() {
        previewTask?.cancel()
        previewTask = nil
        previewAttempts = 0
        previewRetryAfter = 0
        preview = nil
        showTailPrompt = false
    }

    private func updatePreview(position: Double, duration: Double) {
        guard store.preferences.prefetchNextEpisode, hasNextEpisode,
              let server = currentRequest.server, !currentRequest.isLive else { return }
        let left = duration - position
        guard left <= 30 else {
            if previewAttempts > 0 || showTailPrompt { clearPreview() }
            return
        }
        let prompt = left <= 8 && !skipAutoNext && store.preferences.autoPlayNextEpisode
        if prompt != showTailPrompt { showTailPrompt = prompt }
        guard previewTask == nil, !switchingEpisode, !mpv.isPaused, !mpv.isBuffering else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let preview, !preview.needsRefresh { return }
        guard now >= previewRetryAfter, previewAttempts < 2 else { return }
        preview = nil
        previewAttempts += 1
        previewRetryAfter = now + 6
        let next = episodes.items[episodes.index + 1]
        guard next.type == "Episode" else { return }
        let nextStart = effectiveStartPosition(for: next, server: server)
        let session = activeSessionId
        previewTask = Task { @MainActor in
            defer { if !Task.isCancelled, activeSessionId == session { previewTask = nil } }
            guard let info = try? await EmbyClient.shared.resolvePlayback(server: server, item: next, preview: true),
                  !Task.isCancelled, isPlayerAlive, activeSessionId == session,
                  info.headers.isEmpty, store.embyInitialHTTPProxy(for: info.streamURL) == nil,
                  RangeStream.eligible(info.streamURL) else { return }
            let source = info.selectedSource
            let listed = next.mediaSources.first { $0.id == source.id }
            let matchKey = RangeStream.previewMatchKey(
                for: info.streamURL,
                serverOrigin: URL(string: server.activeURL),
                itemId: next.id,
                mediaSourceId: info.mediaSourceId,
                isTranscoding: info.isTranscoding
            )
            guard matchKey != nil else { return }
            preview = RangeStream.Preview(
                url: info.streamURL,
                allowSelfSigned: info.allowInsecureTLS,
                bitrate: EmbyClient.resolvedBitrate(resolution: info, item: next),
                size: source.size ?? listed?.size,
                duration: next.durationSeconds,
                matchKey: matchKey,
                startPosition: nextStart
            )
        }
    }

    private func autoAdvance(_ session: UInt64) {
        guard store.preferences.autoPlayNextEpisode, hasNextEpisode, !skipAutoNext,
              !switchingEpisode, activePanel != .episodes else { return }
        if store.preferences.prefetchNextEpisode {
            playEpisode(at: episodes.index + 1)
        } else {
            startNextEpisodeCountdown(for: session)
        }
    }

    private func startPlayback(for req: PlaybackRequest, preserveDanmaku: Bool = false,
                               compatibility: Bool = false, resumeAt: Double? = nil, paused: Bool = false,
                               seed: RangeStream.Seed? = nil) {
        clearPreview()
        switchingEpisode = false
        skipAutoNext = false
        // Reopening the same URL for a transport retry must not stop its active transcode.
        let retry = compatibility || (req.hasFallenBackToProxy && !currentRequest.hasFallenBackToProxy)
        if playbackPhase == .running, retry {
            retryCheckpoint = confirmedPosition
        } else {
            if playbackPhase == .running {
                closeCurrentPlaybackSession(markPlayed: false, refreshHome: false)
            }
            retryCheckpoint = nil
            playbackPhase = .loading
        }
        currentRequest = req
        lastServerReportTime = .distantPast
        cancelNextEpisodeCountdown()
        proxySlowMonitorTask?.cancel()
        proxySlowMonitorTask = nil
        // A transport fallback keeps the same movie. Don't strand an in-flight
        // segment download at its preview count when only the reader changes.
        if !preserveDanmaku {
            danmakuRequestId += 1
            danmakuTask?.cancel()
            danmakuTask = nil
            isLoadingDanmaku = false
        }
        isScrubbing = false

        let seedMatchKey: String? = {
            guard let server = req.server, let item = req.embyItem else { return nil }
            return RangeStream.previewMatchKey(
                for: req.streamURL,
                serverOrigin: URL(string: server.activeURL),
                itemId: item.id,
                mediaSourceId: req.mediaSourceId,
                isTranscoding: req.isTranscoding
            )
        }()

        let sessionId = mpv.load(
            url: req.streamURL,
            externalAudioURL: req.externalAudioURL,
            headers: req.headers,
            httpProxy: req.httpProxy,
            allowInsecureTLS: req.allowInsecureTLS,
            startPosition: req.isLive ? 0 : (resumeAt ?? req.startPosition),
            hardwareDecoding: store.preferences.hardwareDecoding,
            anime4KMode: store.preferences.anime4KMode,
            volume: store.preferences.defaultVolume,
            speed: sessionSpeed,
            autoSelectSubtitle: store.preferences.autoSelectSubtitle,
            preferredSubtitleLanguage: store.preferences.preferredSubtitleLanguage,
            subtitleFontName: store.preferences.subtitleFontName,
            subtitleFontSize: store.preferences.subtitleFontSize,
            overrideASSSubtitleFont: store.preferences.overrideASSSubtitleFont,
            externalSubtitles: req.externalSubtitles,
            useRanges: req.embyItem != nil && !req.isLive && !compatibility,
            seed: seed,
            seedMatchKey: seedMatchKey,
            paused: paused
        )
        activeSessionId = sessionId
        updateNowPlaying()

        mpv.onSubtitleFailure = { showOSD("部分外挂字幕加载失败") }
        mpv.onPlaybackRestart = { sid, position in
            guard isPlayerAlive, sid == activeSessionId else { return }
            retryCheckpoint = nil
            defer { updateNowPlaying() }
            if playbackPhase == .running {
                let dur = mpv.duration > 0 ? mpv.duration : currentRequest.durationHint
                recordSessionConfirmedPosition(position: position, duration: dur)
                return
            }
            guard (playbackPhase == .loading || playbackPhase == .ended), !mpv.isAtEOF else { return }
            cancelNextEpisodeCountdown()
            beginPlaybackCycle(sessionId: sid, position: position)
        }
        mpv.onProgressTick = { sid, pos, dur in
            handleProgressTick(sessionId: sid, position: pos, duration: dur)
        }
        mpv.onEOFReached = { sid in
            handlePlaybackFinished(sessionId: sid)
        }
        mpv.onPlaybackError = { sid, reason, detail in
            handlePlaybackError(sessionId: sid, reason: reason, detail: detail)
        }

        startEmbyProxySlowMonitorIfNeeded(for: req, sessionId: sessionId)

        mpv.setSubtitleLifted(store.preferences.liftSubtitleForHUD && isHUDVisible, animated: false)
        mpv.setStatsPanelVisible(activePanel == .stats)

        if !preserveDanmaku {
            // Auto-match danmaku
            let seedKeyword = req.seriesTitle ?? req.title
            danmakuSearchQuery = DanmakuService.cleanTitleForSearch(seedKeyword)
            danmakuComments = []
            danmakuCandidates = []
            selectedCandidateId = nil

            if !store.preferences.danmaku.enabled {
                danmakuStatusText = "弹幕已关闭"
            } else if req.isRemoteStream {
                danmakuStatusText = "网络流未自动匹配弹幕（可手动搜索）"
            } else {
                startDanmakuSearch(keyword: danmakuSearchQuery, autoLoadBest: true)
            }
        }
    }

    private func togglePlayback(showStatus: Bool = false) {
        if mpv.isAtEOF && (isEffectivelyLive || mpv.fileUnloadedAtEOF) {
            retryCurrentPlayback(fromStart: true)
            return
        }
        mpv.togglePlayPause()
        if showStatus { showOSD(mpv.pauseIntent ? "已暂停" : "继续播放") }
    }

    private var hasDanmakuToKeep: Bool { isLoadingDanmaku || !danmakuComments.isEmpty }

    private func retryCurrentPlayback(fromStart: Bool = false) {
        cancelNextEpisodeCountdown()
        let req = currentRequest
        let restart = fromStart || isEffectivelyLive
        let resumePos = restart ? 0 : mpv.retryPosition
        let paused = !restart && mpv.pauseIntent
        if req.isLocal {
            startPlayback(for: req, preserveDanmaku: hasDanmakuToKeep, resumeAt: resumePos, paused: paused)
            return
        }
        if req.isRemoteStream {
            guard let sourceURL = req.sourceURLString else {
                startPlayback(for: req, preserveDanmaku: hasDanmakuToKeep, resumeAt: resumePos, paused: paused)
                return
            }
            episodeLoadVersion += 1
            let version = episodeLoadVersion
            episodeLoadTask?.cancel()
            let qualityPref = req.qualityPreference
            let resolverMode = req.resolverMode
            let referer = req.customReferer
            let userAgent = req.customUserAgent

            showOSD("正在重新解析网络流...")
            episodeLoadTask = Task {
                do {
                    let resolved = try await StreamResolver.resolve(
                        rawURL: sourceURL,
                        quality: qualityPref,
                        mode: resolverMode,
                        customReferer: referer,
                        customUserAgent: userAgent
                    )
                    guard !Task.isCancelled, version == episodeLoadVersion, isPlayerAlive else { return }
                    let refreshed = PlaybackRequest(
                        title: resolved.title,
                        seriesTitle: nil,
                        seasonNumber: nil,
                        episodeNumber: nil,
                        streamURL: resolved.streamURL,
                        externalAudioURL: resolved.externalAudioURL,
                        headers: resolved.headers,
                        httpProxy: resolved.httpProxy,
                        allowInsecureTLS: false,
                        startPosition: resolved.isLive ? 0 : resumePos,
                        durationHint: resolved.duration,
                        isLocal: false,
                        isLive: resolved.isLive,
                        localFilePath: nil,
                        sourceURLString: sourceURL,
                        qualityPreference: qualityPref,
                        resolverMode: resolverMode,
                        customReferer: referer,
                        customUserAgent: userAgent,
                        server: nil,
                        embyItem: nil,
                        mediaSourceId: nil,
                        externalSubtitles: resolved.externalSubtitles,
                        playlist: [],
                        currentIndex: 0
                    )
                    startPlayback(for: refreshed, preserveDanmaku: hasDanmakuToKeep, paused: paused)
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled, version == episodeLoadVersion, isPlayerAlive else { return }
                    showOSD("重试失败：\(error.localizedDescription)")
                }
            }
            return
        }
        guard let server = req.server, let item = req.embyItem else {
            startPlayback(for: req, preserveDanmaku: hasDanmakuToKeep, resumeAt: resumePos, paused: paused)
            return
        }

        // Re-resolve fresh PlaybackInfo & stream URL on retry (handles expired presigned/CDN URLs — P1-07)
        episodeLoadVersion += 1
        let version = episodeLoadVersion
        episodeLoadTask?.cancel()
        let seriesTitleSnapshot = req.seriesTitle
        let preferredSourceId = req.mediaSourceId

        showOSD("正在重新解析播放地址...")
        episodeLoadTask = Task {
            do {
                let res = try await EmbyClient.shared.resolvePlayback(
                    server: server,
                    item: item,
                    preferredMediaSourceId: preferredSourceId
                )
                guard !Task.isCancelled, version == episodeLoadVersion, isPlayerAlive else { return }
                let refreshed = PlaybackRequest(
                    title: req.title,
                    seriesTitle: seriesTitleSnapshot,
                    seasonNumber: req.seasonNumber,
                    episodeNumber: req.episodeNumber,
                    streamURL: res.streamURL,
                    headers: res.headers,
                    httpProxy: store.embyInitialHTTPProxy(for: res.streamURL),
                    hasFallenBackToProxy: false,
                    expectedBitrateBps: EmbyClient.resolvedBitrate(resolution: res, item: item) ?? req.expectedBitrateBps,
                    allowInsecureTLS: res.allowInsecureTLS,
                    startPosition: resumePos,
                    durationHint: req.durationHint,
                    isLocal: false,
                    localFilePath: nil,
                    server: server,
                    embyItem: item,
                    mediaSourceId: res.mediaSourceId,
                    isTranscoding: res.isTranscoding,
                    playbackSession: res.playbackSession,
                    externalSubtitles: res.externalSubtitles,
                    playlist: episodes.items,
                    currentIndex: episodes.index
                )
                startPlayback(for: refreshed, preserveDanmaku: hasDanmakuToKeep, paused: paused)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, version == episodeLoadVersion, isPlayerAlive else { return }
                showOSD("重试失败：\(error.localizedDescription)")
            }
        }
    }

    private func playEpisode(at index: Int) {
        if currentRequest.isLocal {
            guard let next = store.localRequest(currentRequest.localPlaylist, at: index) else {
                cancelNextEpisodeCountdown()
                return
            }
            activePanel = .none
            closeCurrentPlaybackSession(markPlayed: false, refreshHome: false)
            episodes = EpisodeQueue(items: [], index: index)
            startPlayback(for: next)
            return
        }
        guard index >= 0 && index < episodes.items.count,
              let server = currentRequest.server else { return }
        cancelNextEpisodeCountdown()

        // Capture immutable snapshots before async resolution (P1-02)
        let playlistSnapshot = episodes.items
        let seriesTitleSnapshot = currentRequest.seriesTitle
        let nextItem = playlistSnapshot[index]
        switchingEpisode = true
        activePanel = .none
        let usePreview = index == episodes.index + 1

        episodeLoadVersion += 1
        let version = episodeLoadVersion
        episodeLoadTask?.cancel()

        showOSD("正在加载 \(nextItem.episodeCode ?? nextItem.name)...")
        episodeLoadTask = Task {
            defer { if version == episodeLoadVersion { switchingEpisode = false } }
            do {
                let res = try await EmbyClient.shared.resolvePlayback(server: server, item: nextItem)
                guard !Task.isCancelled, version == episodeLoadVersion, isPlayerAlive else { return }

                // Only close the previous playback session once the next episode resolved and we are committing the switch (P1-04)
                closeCurrentPlaybackSession(markPlayed: false, refreshHome: false)

                let safeStart = effectiveStartPosition(for: nextItem, server: server)

                let nextReq = PlaybackRequest(
                    title: nextItem.displayTitle,
                    seriesTitle: nextItem.seriesName ?? seriesTitleSnapshot,
                    seasonNumber: nextItem.parentIndexNumber,
                    episodeNumber: nextItem.indexNumber,
                    streamURL: res.streamURL,
                    headers: res.headers,
                    httpProxy: store.embyInitialHTTPProxy(for: res.streamURL),
                    hasFallenBackToProxy: false,
                    expectedBitrateBps: EmbyClient.resolvedBitrate(resolution: res, item: nextItem),
                    allowInsecureTLS: res.allowInsecureTLS,
                    startPosition: safeStart,
                    durationHint: nextItem.durationSeconds,
                    isLocal: false,
                    localFilePath: nil,
                    server: server,
                    embyItem: nextItem,
                    mediaSourceId: res.mediaSourceId,
                    isTranscoding: res.isTranscoding,
                    playbackSession: res.playbackSession,
                    externalSubtitles: res.externalSubtitles,
                    playlist: playlistSnapshot,
                    currentIndex: index
                )
                episodes = EpisodeQueue(items: playlistSnapshot, index: index)
                startPlayback(for: nextReq, seed: usePreview ? preview?.snapshot(allowPartial: true) : nil)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, version == episodeLoadVersion, isPlayerAlive else { return }
                showOSD("切集失败：\(error.localizedDescription)")
            }
        }
    }

    private func beginPlaybackCycle(sessionId: UInt64, position: Double) {
        guard isPlayerAlive, sessionId == activeSessionId else { return }
        if playbackPhase == .ended {
            episodeLoadVersion += 1
            episodeLoadTask?.cancel()
            switchingEpisode = false
            clearPreview()
            skipAutoNext = false
        }
        playbackPhase = .running
        reportID = UUID()
        let cycleDuration = mpv.duration > 0 ? mpv.duration : currentRequest.durationHint
        recordSessionConfirmedPosition(position: position, duration: cycleDuration)
        guard !currentRequest.isLocal,
              let server = currentRequest.server,
              let item = currentRequest.embyItem else { return }

        lastServerReportTime = Date()
        let itemId = item.id
        let session = currentRequest.playbackSession
        let sourceId = currentRequest.mediaSourceId
        let startPos = position

        store.enqueueReport {
            await EmbyClient.shared.reportPlaybackStart(
                server: server,
                itemId: itemId,
                mediaSourceId: sourceId,
                session: session,
                positionSeconds: startPos
            )
        }
    }

    private func handleProgressTick(sessionId: UInt64, position: Double, duration: Double) {
        guard isPlayerAlive, sessionId == activeSessionId, playbackPhase == .running, duration > 5 else { return }
        recordSessionConfirmedPosition(position: position, duration: duration)
        updatePreview(position: position, duration: duration)
        store.recordProgress(request: currentRequest, position: position, duration: duration, flushToDisk: false)

        if !currentRequest.isLocal,
           let server = currentRequest.server,
           let item = currentRequest.embyItem,
           Date().timeIntervalSince(lastServerReportTime) >= 10 {
            lastServerReportTime = Date()
            let paused = mpv.isPaused
            let itemId = item.id
            let session = currentRequest.playbackSession
            let sourceId = currentRequest.mediaSourceId
            store.enqueueProgress(id: reportID) {
                await EmbyClient.shared.reportPlaybackProgress(
                    server: server,
                    itemId: itemId,
                    mediaSourceId: sourceId,
                    session: session,
                    positionSeconds: position,
                    isPaused: paused
                )
            }
        }
    }

    private func handlePlaybackFinished(sessionId: UInt64) {
        guard isPlayerAlive, sessionId == activeSessionId, playbackPhase == .running else { return }
        let dur = mpv.duration > 0 ? mpv.duration : currentRequest.durationHint
        if isEffectivelyLive {
            closeCurrentPlaybackSession(markPlayed: false, refreshHome: false)
            playbackPhase = .ended
            updateNowPlaying()
            wakeControls()
            return
        }
        guard MPVController.isNaturalEnd(position: mpv.timePos, duration: dur, live: currentRequest.isLive) else {
            closeCurrentPlaybackSession(markPlayed: false, refreshHome: false)
            mpv.reportInterruption(sessionId)
            return
        }
        closeCurrentPlaybackSession(positionOverride: dur, markPlayed: true, refreshHome: false)
        updateNowPlaying()

        wakeControls()
        autoAdvance(sessionId)
    }

    private func startNextEpisodeCountdown(for sessionId: UInt64) {
        cancelNextEpisodeCountdown()
        nextEpisodeCountdown = 5
        nextEpisodeTask = Task { @MainActor in
            // A cancelled task may not have started yet. Never restore its
            // countdown or overwrite a replacement after suspension.
            for remaining in stride(from: 5, through: 1, by: -1) {
                guard !Task.isCancelled else { return }
                guard isPlayerAlive, sessionId == activeSessionId, mpv.isAtEOF, hasNextEpisode else {
                    cancelNextEpisodeCountdown()
                    return
                }
                nextEpisodeCountdown = remaining
                do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            nextEpisodeCountdown = nil
            nextEpisodeTask = nil
            guard isPlayerAlive, sessionId == activeSessionId, mpv.isAtEOF, hasNextEpisode else { return }
            playEpisode(at: episodes.index + 1)
        }
    }

    private func cancelNextEpisodeCountdown() {
        nextEpisodeTask?.cancel()
        nextEpisodeTask = nil
        nextEpisodeCountdown = nil
    }

    /// Idempotent session teardown shared by EOF, episode switch, and exit (P1-04).
    private func closeCurrentPlaybackSession(
        positionOverride: Double? = nil,
        markPlayed: Bool,
        refreshHome: Bool,
        checkpointed: Bool = false
    ) {
        defer {
            if refreshHome, !refreshQueued, !currentRequest.isLocal {
                refreshQueued = true
                let appStore = store
                let reports = appStore.pendingReport
                Task {
                    await reports?.value
                    guard appStore.activePlayback == nil else { return }
                    await appStore.refreshHome()
                }
            }
        }
        guard playbackPhase == .running else { return }
        playbackPhase = markPlayed ? .ended : .closed

        let pos = positionOverride ?? confirmedPosition
        let dur = (mpv.duration > 0 ? mpv.duration : currentRequest.durationHint)
        recordSessionConfirmedPosition(position: pos, duration: dur, completed: markPlayed)
        if dur > 5, !checkpointed {
            store.recordProgress(request: currentRequest, position: pos, duration: dur, flushToDisk: true)
        }

        if !currentRequest.isLocal,
           let server = currentRequest.server,
           let item = currentRequest.embyItem {
            let itemId = item.id
            let session = currentRequest.playbackSession
            let sourceId = currentRequest.mediaSourceId
            store.discardProgress(id: reportID)
            store.enqueueReport {
                await EmbyClient.shared.reportPlaybackStopped(
                    server: server,
                    itemId: itemId,
                    mediaSourceId: sourceId,
                    session: session,
                    positionSeconds: pos
                )
                if markPlayed {
                    try? await EmbyClient.shared.setPlayed(server: server, itemId: itemId, isPlayed: true)
                }
            }
        }
    }

    private func handlePlaybackError(sessionId: UInt64, reason: String, detail: String?) {
        guard isPlayerAlive, sessionId == activeSessionId else { return }
        proxySlowMonitorTask?.cancel()
        proxySlowMonitorTask = nil

        if mpv.usingRanges, currentRequest.embyItem != nil, !mpv.isAtEOF {
            let resume = mpv.retryPosition
            showOSD(mpv.failedTarget == nil ? "分段读取不可用，切换兼容模式" : "切换兼容模式，重试定位")
            startPlayback(for: currentRequest, preserveDanmaku: hasDanmakuToKeep,
                          compatibility: true, resumeAt: resume, paused: mpv.pauseIntent)
            return
        }
        guard currentRequest.embyItem != nil, !mpv.isAtEOF,
              currentRequest.httpProxy == nil,
              !currentRequest.hasFallenBackToProxy,
              let proxy = store.embyFallbackHTTPProxy(for: currentRequest.streamURL) else {
            closeCurrentPlaybackSession(markPlayed: false, refreshHome: false)
            updateNowPlaying()
            return
        }
        fallbackCurrentEmbyToSystemProxy(
            proxy: proxy,
            reason: "直连失败（\(detail ?? reason)）",
            osdText: "直连失败，已自动切换系统代理重试"
        )
    }

    static func embySlowThresholdKBps(for expectedBitrateBps: Int?) -> Double {
        if let bps = expectedBitrateBps, bps > 0 {
            let sourceKBps = Double(bps) / 8.0 / 1024.0
            return min(2500.0, max(600.0, sourceKBps * 0.45))
        }
        return 1200.0
    }

    private func startEmbyProxySlowMonitorIfNeeded(for req: PlaybackRequest, sessionId: UInt64) {
        proxySlowMonitorTask?.cancel()
        proxySlowMonitorTask = nil

        guard req.embyItem != nil,
              req.httpProxy == nil,
              !req.hasFallenBackToProxy,
              let proxy = store.embyFallbackHTTPProxy(for: req.streamURL) else {
            return
        }

        let slowThresholdKBps = Self.embySlowThresholdKBps(for: req.expectedBitrateBps)

        proxySlowMonitorTask = Task {
            var connectWaitSeconds = 0
            var slowBufferSeconds = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }

                let triggerReason: (String, String)? = await MainActor.run {
                    guard isPlayerAlive,
                          sessionId == activeSessionId,
                          currentRequest.embyItem != nil,
                          currentRequest.httpProxy == nil,
                          !currentRequest.hasFallenBackToProxy,
                          mpv.errorMessage == nil else {
                        return ("__STOP__", "")
                    }

                    if !mpv.hasLoadedFile {
                        connectWaitSeconds += 1
                        if connectWaitSeconds >= 10 {
                            return ("直连起播超过 10 秒无响应", "直连响应过慢，已自动切换系统代理")
                        }
                        return nil
                    }

                    // Positioning deliberately raises isBuffering. It has its own timeout.
                    if mpv.isBuffering && !mpv.isPaused && mpv.pendingPosition == nil {
                        let speedKBps = mpv.latestCacheSpeedKBps
                        if speedKBps < slowThresholdKBps {
                            slowBufferSeconds += 1
                            if slowBufferSeconds >= 8 {
                                return (
                                    String(format: "直连持续低速缓冲（%.0f KB/s < 阈值 %.0f KB/s）", speedKBps, slowThresholdKBps),
                                    "直连速度过慢，已自动切换系统代理"
                                )
                            }
                        } else {
                            slowBufferSeconds = 0
                        }
                    } else {
                        slowBufferSeconds = 0
                    }
                    return nil
                }

                if let (reason, osd) = triggerReason {
                    if reason == "__STOP__" { return }
                    await MainActor.run {
                        guard isPlayerAlive, sessionId == activeSessionId, mpv.pendingPosition == nil,
                              !Task.isCancelled, !mpv.isAtEOF else { return }
                        fallbackCurrentEmbyToSystemProxy(proxy: proxy, reason: reason, osdText: osd)
                    }
                    return
                }
            }
        }
    }

    private func fallbackCurrentEmbyToSystemProxy(proxy: String, reason: String, osdText: String) {
        proxySlowMonitorTask?.cancel()
        proxySlowMonitorTask = nil
        let req = currentRequest
        guard req.embyItem != nil, req.httpProxy == nil, !req.hasFallenBackToProxy else { return }

        let resumePos = mpv.retryPosition
        PlaybackLogger.shared.record(
            level: "INFO",
            category: "proxy-fallback",
            message: "switching Emby stream to system proxy reason=\(reason) resume=\(Int(resumePos))s"
        )
        let fallbackReq = PlaybackRequest(
            title: req.title,
            seriesTitle: req.seriesTitle,
            seasonNumber: req.seasonNumber,
            episodeNumber: req.episodeNumber,
            streamURL: req.streamURL,
            externalAudioURL: req.externalAudioURL,
            headers: req.headers,
            httpProxy: proxy,
            hasFallenBackToProxy: true,
            expectedBitrateBps: req.expectedBitrateBps,
            allowInsecureTLS: req.allowInsecureTLS,
            startPosition: resumePos,
            durationHint: req.durationHint,
            isLocal: false,
            isLive: req.isLive,
            localFilePath: nil,
            sourceURLString: req.sourceURLString,
            qualityPreference: req.qualityPreference,
            resolverMode: req.resolverMode,
            customReferer: req.customReferer,
            customUserAgent: req.customUserAgent,
            server: req.server,
            embyItem: req.embyItem,
            mediaSourceId: req.mediaSourceId,
            isTranscoding: req.isTranscoding,
            playbackSession: req.playbackSession,
            externalSubtitles: req.externalSubtitles,
            playlist: episodes.items,
            currentIndex: episodes.index
        )
        showOSD(osdText)
        startPlayback(for: fallbackReq, preserveDanmaku: hasDanmakuToKeep, paused: mpv.pauseIntent)
    }

    private func exitPlayer() {
        isPlayerAlive = false
        restorePointer()
        nowPlaying.stop()
        clearPreview()
        episodeLoadTask?.cancel()
        proxySlowMonitorTask?.cancel()
        proxySlowMonitorTask = nil
        if isFullscreen {
            toggleFullscreen()
        }
        cancelNextEpisodeCountdown()
        flushPreferenceSaveIfNeeded()
        closeCurrentPlaybackSession(markPlayed: false, refreshHome: true)
        mpv.stop()
        onClose()
    }

    // MARK: - Danmaku Actions (Each episode change and new selection invalidates the previous operation — P1-12/13/14, P2-06)

    private func beginDanmakuOperation() -> Int {
        danmakuTask?.cancel()
        danmakuTask = nil
        danmakuRequestId += 1
        return danmakuRequestId
    }

    private func isCurrentDanmakuOp(_ reqId: Int) -> Bool {
        isPlayerAlive && reqId == danmakuRequestId && !Task.isCancelled
    }

    private var danmakuPrivacy: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("联网匹配会将片名、集号或搜索词发送给所选的第三方弹幕服务。")
                .font(.callout)
            HStack {
                Button("仅本地") {
                    store.preferences.danmaku.onlineMatching = false
                    store.saveToDisk()
                }.disabled(store.preferences.danmaku.onlineMatching == false)
                Button("允许联网匹配") {
                    store.preferences.danmaku.onlineMatching = true
                    store.saveToDisk()
                }.disabled(store.preferences.danmaku.onlineMatching == true)
            }
        }
    }

    private func startDanmakuSearch(keyword: String, autoLoadBest: Bool) {
        guard store.preferences.danmaku.onlineMatching == true else {
            danmakuStatusText = "未开启联网匹配，可导入本地弹幕"
            return
        }
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            danmakuStatusText = "请输入片名关键词搜索弹幕"
            return
        }

        let op = beginDanmakuOperation()
        let seasonNum = currentRequest.seasonNumber
        let episodeNum = currentRequest.episodeNumber
        let dmSettings = store.preferences.danmaku

        isLoadingDanmaku = true
        danmakuStatusText = "正在搜索「\(trimmed)」..."

        danmakuTask = Task {
            let searchResult = await DanmakuService.shared.searchCandidates(
                keyword: trimmed,
                seasonNumber: seasonNum,
                episodeNumber: episodeNum,
                settings: dmSettings
            )
            guard isCurrentDanmakuOp(op) else { return }

            danmakuCandidates = searchResult.candidates
            if searchResult.candidates.isEmpty {
                isLoadingDanmaku = false
                if let warning = searchResult.warnings.first {
                    danmakuStatusText = "弹幕搜索异常：\(warning)"
                    if autoLoadBest { showOSD(warning) }
                } else {
                    danmakuStatusText = "未匹配到弹幕，可尝试修改关键词或导入 XML"
                }
                return
            }

            if autoLoadBest {
                if let best = searchResult.autoCandidate(season: seasonNum, episode: episodeNum) {
                    await executeSelectDanmakuCandidate(best, op: op, settings: dmSettings)
                } else {
                    isLoadingDanmaku = false
                    if let ep = episodeNum {
                        danmakuStatusText = "未精确匹配到第 \(ep) 集，请从下方候选列表中手动选择"
                    } else {
                        danmakuStatusText = "找到 \(searchResult.candidates.count) 条匹配结果，请手动选择"
                    }
                }
            } else {
                isLoadingDanmaku = false
                if let warn = searchResult.warnings.first {
                    danmakuStatusText = "找到 \(searchResult.candidates.count) 条结果（部分源异常：\(warn)）"
                } else {
                    danmakuStatusText = "找到 \(searchResult.candidates.count) 条匹配结果，请选择"
                }
            }
        }
    }

    private func startSelectDanmakuCandidate(_ candidate: DanmakuCandidate) {
        guard store.preferences.danmaku.onlineMatching == true else { return }
        let op = beginDanmakuOperation()
        let dmSettings = store.preferences.danmaku
        danmakuTask = Task {
            await executeSelectDanmakuCandidate(candidate, op: op, settings: dmSettings)
        }
    }

    private func executeSelectDanmakuCandidate(
        _ candidate: DanmakuCandidate,
        op: Int,
        settings: DanmakuSettings
    ) async {
        guard isCurrentDanmakuOp(op) else { return }
        isLoadingDanmaku = true
        danmakuStatusText = "正在拉取 \(candidate.platformLabel) 弹幕..."
        do {
            let result = try await DanmakuService.shared.fetchComments(
                for: candidate, settings: settings, position: mpv.timePos
            ) { preview in
                guard isCurrentDanmakuOp(op) else { return }
                danmakuComments = preview.comments
                selectedCandidateId = candidate.id
                danmakuStatusText = "\(candidate.platformLabel) · \(preview.coverageText) · 正在补齐…"
            }
            guard isCurrentDanmakuOp(op) else { return }
            let loaded = result.comments
            selectedCandidateId = candidate.id
            danmakuComments = loaded
            danmakuStatusText = "\(candidate.platformLabel) · \(candidate.title)（\(loaded.count) 条）"
            danmakuStatusText += " · \(result.coverageText)"
            if !loaded.isEmpty || result.isPartial {
                let note = result.isPartial || result.totalSegments > 0 || result.xmlFallback ? " · \(result.coverageText)" : ""
                showOSD("\(candidate.platformLabel)弹幕 · 已加载 \(loaded.count) 条\(note)")
            }
            isLoadingDanmaku = false
        } catch is CancellationError {
            return
        } catch {
            guard isCurrentDanmakuOp(op) else { return }
            // Preserve existing comments on error (P2-06)
            danmakuStatusText = "拉取弹幕失败：\(error.localizedDescription)"
            showOSD("弹幕拉取失败")
            isLoadingDanmaku = false
        }
    }

    private func startLoadFromBilibiliLink(_ link: String) {
        guard store.preferences.danmaku.onlineMatching == true else { return }
        let op = beginDanmakuOperation()
        isLoadingDanmaku = true
        danmakuStatusText = "正在解析 B站 链接..."
        danmakuTask = Task {
            do {
                let result = try await DanmakuService.shared.resolveBilibiliURL(link)
                guard isCurrentDanmakuOp(op) else { return }
                selectedCandidateId = nil
                danmakuComments = result.comments
                danmakuStatusText = "B站链接 · \(result.title)（\(result.comments.count) 条）"
                danmakuStatusText += " · " + result.coverage
                showOSD(danmakuStatusText)
                danmakuBiliURLInput = ""
                isLoadingDanmaku = false
            } catch is CancellationError {
                return
            } catch {
                guard isCurrentDanmakuOp(op) else { return }
                danmakuStatusText = error.localizedDescription
                showOSD("B站链接解析失败")
                isLoadingDanmaku = false
            }
        }
    }

    private func pickLocalDanmakuFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.xml, .json]
        panel.allowsMultipleSelection = false
        panel.title = "选择本地弹幕文件 (XML / JSON)"
        if panel.runModal() == .OK, let url = panel.url {
            // Immediately invalidate any in-flight auto-match so local import is never overwritten (P1-13)
            // Parse off the main thread so large XML files never block UI (P1-14)
            let op = beginDanmakuOperation()
            isLoadingDanmaku = true
            danmakuStatusText = "正在解析本地弹幕 \(url.lastPathComponent)..."

            danmakuTask = Task {
                do {
                    let worker = Task.detached(priority: .userInitiated) {
                        try DanmakuService.shared.loadLocalResult(url: url)
                    }
                    let imported = try await withTaskCancellationHandler {
                        try await worker.value
                    } onCancel: { worker.cancel() }
                    guard isCurrentDanmakuOp(op) else { return }
                    selectedCandidateId = nil
                    let loaded = imported.comments
                    danmakuComments = loaded
                    danmakuStatusText = "本地弹幕：\(url.lastPathComponent)（\(loaded.count) 条）"
                    if imported.isPartial { danmakuStatusText += " · \(imported.coverageText)" }
                    showOSD(danmakuStatusText)
                    isLoadingDanmaku = false
                } catch is CancellationError {
                    return
                } catch {
                    guard isCurrentDanmakuOp(op) else { return }
                    danmakuStatusText = "弹幕文件解析失败：\(error.localizedDescription)"
                    showOSD("本地弹幕解析失败")
                    isLoadingDanmaku = false
                }
            }
        }
    }

    private func pickExternalSubtitle() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.title = "选择外挂字幕文件 (.ass / .srt / .vtt)"
        if panel.runModal() == .OK, let url = panel.url {
            mpv.addExternalSubtitle(url: url, title: url.lastPathComponent)
            showOSD("已加载外挂字幕")
        }
    }

    private func applySubtitlePreferences() {
        store.saveToDisk()
        mpv.applySubtitleStyle(
            fontName: store.preferences.subtitleFontName,
            fontSize: store.preferences.subtitleFontSize,
            overrideASS: store.preferences.overrideASSSubtitleFont
        )
    }

    // MARK: - HUD, Window & Keyboard Helpers

    private func schedulePreferenceSave() {
        preferenceSaveTask?.cancel()
        preferenceSaveTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            store.saveToDisk()
            preferenceSaveTask = nil
        }
    }

    private func flushPreferenceSaveIfNeeded() {
        guard let task = preferenceSaveTask else { return }
        task.cancel()
        preferenceSaveTask = nil
        store.saveToDisk(immediate: true)
    }

    private func changeSpeed(_ speed: Double, feedback: Bool = true) {
        guard speed.isFinite else { return }
        sessionSpeed = min(PlaybackSpeedScale.maxSpeed, max(PlaybackSpeedScale.minSpeed, (speed * 100).rounded() / 100))
        if sessionSpeed != 1 { lastSpeed = sessionSpeed }
        mpv.setSpeed(sessionSpeed)
        updateNowPlaying()
        if store.preferences.rememberSpeed {
            store.preferences.selectSpeed(sessionSpeed)
            schedulePreferenceSave()
        }
        if feedback { showOSD("倍速 " + PlaybackSpeedScale.fixedLabel(sessionSpeed)) }
    }

    private var speedMenu: some View {
        let currentSpeed = sessionSpeed
        let isNormalSpeed = abs(currentSpeed - 1.0) < 0.001
        let canDecrease = currentSpeed > PlaybackSpeedScale.minSpeed + 0.001
        let canIncrease = currentSpeed < PlaybackSpeedScale.maxSpeed - 0.001
        return VStack(spacing: 12) {
            // Header: title + optional reset chip + fixed-width − / speed / + fine stepper
            HStack(spacing: 8) {
                Text("播放速度")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))

                if !isNormalSpeed {
                    Button("原速") {
                        changeSpeed(1.0, feedback: false)
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Color.white.opacity(0.14), in: Capsule())
                    .buttonStyle(.plain)
                    .help("恢复 1.00× 原速")
                }

                Spacer()

                HStack(spacing: 4) {
                    Button {
                        changeSpeed(
                            PlaybackSpeedScale.stepped(from: currentSpeed, delta: -PlaybackSpeedScale.fineStep),
                            feedback: false
                        )
                    } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.white.opacity(canDecrease ? 0.92 : 0.35))
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canDecrease)
                    .help("减速 0.05×")

                    Text(PlaybackSpeedScale.fixedLabel(currentSpeed))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .frame(width: 50, alignment: .center)

                    Button {
                        changeSpeed(
                            PlaybackSpeedScale.stepped(from: currentSpeed, delta: PlaybackSpeedScale.fineStep),
                            feedback: false
                        )
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.white.opacity(canIncrease ? 0.92 : 0.35))
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canIncrease)
                    .help("加速 0.05×")
                }
            }

            // Smooth custom precision slider (0.25×–2.00× spans 80% of track; zero cramped ticks)
            SpeedSlider(value: currentSpeed) { next in
                changeSpeed(next, feedback: false)
            }

            // Compact 3×3 preset grid
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3),
                spacing: 6
            ) {
                ForEach(speedOptions, id: \.self) { speed in
                    let selected = abs(currentSpeed - speed) < 0.001
                    Button {
                        changeSpeed(speed)
                        showSpeedPopover = false
                    } label: {
                        Text(PlaybackSpeedScale.presetLabel(speed))
                            .font(.system(size: 12, weight: selected ? .semibold : .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(selected ? Color.black : .white.opacity(0.9))
                            .frame(maxWidth: .infinity)
                            .frame(height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(selected ? Color.white.opacity(0.95) : Color.white.opacity(0.09))
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider().overlay(Color.white.opacity(0.14))

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("倍速快捷键")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { store.preferences.speedShortcuts },
                        set: { store.preferences.speedShortcuts = $0; store.saveToDisk() }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(palette.success)
                }
                Text("A −0.1  ·  S 原速 / 上次  ·  D +0.1")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .padding(14)
        .frame(width: 284)
        .preferredColorScheme(.dark)
    }

    private func togglePanel(_ panel: PlayerSidePanel) {
        if panel == .episodes { cancelNextEpisodeCountdown() }
        withAnimation(.easeOut(duration: 0.22)) {
            activePanel = activePanel == panel ? .none : panel
        }
        wakeControls()
    }

    private func updateNowPlaying() {
        let playing = playbackPhase == .running && !mpv.isPaused && !mpv.isAtEOF &&
            !mpv.isBuffering && mpv.hasLoadedFile && mpv.errorMessage == nil
        nowPlaying.update(title: currentRequest.title, position: mpv.timePos, duration: mpv.duration,
                          rate: playing ? sessionSpeed : 0, previous: hasPreviousEpisode, next: hasNextEpisode)
    }

    private func restorePointer() {
        if hidPointer {
            NSCursor.setHiddenUntilMouseMoves(false)
            hidPointer = false
        }
    }

    private func wakeControls() {
        restorePointer()
        lastHoverWakeAt = CACurrentMediaTime()
        if !showControls {
            withAnimation(.easeOut(duration: 0.18)) { showControls = true }
        }
        hideControlsTask?.cancel()
        hideControlsTask = Task {
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if !isScrubbing && activePanel == .none && !showAnime4KPopover && !showSpeedPopover && !showAspectPopover && !mpv.isPaused {
                    withAnimation(.easeIn(duration: 0.3)) {
                        showControls = false
                    }
                    if isFullscreen, isPlayerAlive, playbackPhase == .running, NSApp.isActive,
                       let host = mpv.videoHost, let window = host.window, window.isKeyWindow,
                       host.bounds.contains(host.convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
                        NSCursor.setHiddenUntilMouseMoves(true)
                        hidPointer = true
                    }
                }
            }
        }
    }

    private func showOSD(_ text: String) {
        osdTask?.cancel()
        withAnimation(.easeOut(duration: 0.16)) {
            osdBanner = text
        }
        osdTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeIn(duration: 0.22)) {
                    osdBanner = nil
                }
            }
        }
    }

    private func toggleFullscreen() {
        if let window = mpv.videoHost?.window {
            window.toggleFullScreen(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                isFullscreen = window.styleMask.contains(.fullScreen)
            }
        }
    }

    // The URL sheet can still be key when PlayerView appears. Resolve the
    // actual host window for each event, including after full-screen transitions.
    static func acceptsKey(_ event: NSEvent, in host: NSWindow?) -> Bool {
        guard let host, let target = event.window ?? NSApp.keyWindow, target === host,
              NSApp.modalWindow == nil, host.attachedSheet == nil,
              !(host.firstResponder is NSTextView),
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        return true
    }

    private func installKeyboardMonitor() {
        removeKeyboardMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard isPlayerAlive, Self.acceptsKey(event, in: mpv.videoHost?.window) else { return event }
            switch event.keyCode {
            case 49: // Space
                if !event.isARepeat {
                    cancelNextEpisodeCountdown()
                    togglePlayback(showStatus: true)
                    wakeControls()
                }
                return nil
            case 123, 124: // Left / right
                guard mpv.hasLoadedFile else {
                    showOSD("媒体尚未就绪")
                    return nil
                }
                guard canSeek else {
                    showOSD("当前流不支持快进或快退")
                    return nil
                }
                cancelNextEpisodeCountdown()
                let step: Double = event.modifierFlags.contains(.shift) ? 30 : 5
                let forward = event.keyCode == 124
                mpv.seekRelative(forward ? step : -step)
                if let target = mpv.pendingPosition {
                    showOSD("\(forward ? "快进" : "快退") \(Int(step)) 秒 · \(formatTime(target))")
                }
                wakeControls()
                return nil
            case 125, 126: // Down / up
                // Accumulate repeats against the requested volume, even while
                // mpv is busy delivering an earlier volume observation.
                let delta = event.keyCode == 126 ? 5.0 : -5.0
                let next = max(0, min(150, store.preferences.defaultVolume + delta))
                mpv.setVolume(next)
                store.preferences.defaultVolume = next
                schedulePreferenceSave()
                showOSD("音量 \(Int(next))%")
                wakeControls()
                return nil
            case 53: // Esc
                if !event.isARepeat {
                    if activePanel != .none {
                        withAnimation(.easeOut(duration: 0.2)) { activePanel = .none }
                    } else if isFullscreen {
                        toggleFullscreen()
                    } else {
                        exitPlayer()
                    }
                }
                return nil
            default:
                if let ch = event.charactersIgnoringModifiers?.lowercased() {
                    if store.preferences.speedShortcuts && ["a", "s", "d"].contains(ch) {
                        let speed = sessionSpeed
                        if ch == "s" {
                            if !event.isARepeat { changeSpeed(speed == 1 ? lastSpeed : 1) }
                        } else {
                            changeSpeed(speed + (ch == "d" ? 0.1 : -0.1))
                        }
                        return nil
                    }
                    if ch == "e", canBrowseEpisodes {
                        if !event.isARepeat { togglePanel(.episodes) }
                        return nil
                    }
                    if ch == "f" {
                        if !event.isARepeat { toggleFullscreen() }
                        return nil
                    } else if ch == "m" {
                        if !event.isARepeat {
                            mpv.toggleMute()
                            showOSD(mpv.isMuted ? "已静音" : "取消静音")
                        }
                        return nil
                    } else if ch == "d" {
                        if !event.isARepeat {
                            store.preferences.danmaku.enabled.toggle()
                            store.saveToDisk()
                            showOSD(store.preferences.danmaku.enabled ? "弹幕已开启" : "弹幕已关闭")
                        }
                        return nil
                    }
                }
                return event
            }
        }
    }

    private func removeKeyboardMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}

private struct SpeedSlider: View {
    let value: Double
    let onChange: (Double) -> Void

    @State private var isDragging: Bool = false

    private let knobDiameter: CGFloat = 14
    private let activeKnobDiameter: CGFloat = 16
    private let trackHeight: CGFloat = 5

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let radius = knobDiameter / 2
                let usableWidth = max(1, geo.size.width - knobDiameter)
                let fraction = PlaybackSpeedScale.fraction(for: value)
                let knobX = radius + usableWidth * fraction
                let oneX = radius + usableWidth * PlaybackSpeedScale.fraction(for: 1.0)
                let twoX = radius + usableWidth * PlaybackSpeedScale.fraction(for: 2.0)
                let barHeight = isDragging ? 6 : trackHeight
                let currentKnob = isDragging ? activeKnobDiameter : knobDiameter

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.18))
                        .frame(height: barHeight)

                    Capsule()
                        .fill(Color.white.opacity(0.92))
                        .frame(width: max(barHeight, knobX), height: barHeight)

                    Circle()
                        .fill(value > 1.001 ? Color.black.opacity(0.35) : Color.white.opacity(0.45))
                        .frame(width: 3.5, height: 3.5)
                        .position(x: oneX, y: geo.size.height / 2)

                    Circle()
                        .fill(value > 2.001 ? Color.black.opacity(0.35) : Color.white.opacity(0.35))
                        .frame(width: 3, height: 3)
                        .position(x: twoX, y: geo.size.height / 2)

                    Circle()
                        .fill(Color.white)
                        .frame(width: currentKnob, height: currentKnob)
                        .shadow(color: .black.opacity(0.45), radius: isDragging ? 5 : 3, y: 1)
                        .position(x: knobX, y: geo.size.height / 2)
                }
                .animation(.easeOut(duration: 0.1), value: isDragging)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            isDragging = true
                            let rawFrac = (drag.location.x - radius) / usableWidth
                            let next = PlaybackSpeedScale.speed(fromFraction: rawFrac)
                            if abs(next - value) > 0.001 {
                                onChange(next)
                            }
                        }
                        .onEnded { drag in
                            let rawFrac = (drag.location.x - radius) / usableWidth
                            let next = PlaybackSpeedScale.speed(fromFraction: rawFrac)
                            if abs(next - value) > 0.001 {
                                onChange(next)
                            }
                            isDragging = false
                        }
                )
            }
            .frame(height: 22)

            GeometryReader { geo in
                let radius = knobDiameter / 2
                let usableWidth = max(1, geo.size.width - knobDiameter)
                let oneX = radius + usableWidth * PlaybackSpeedScale.fraction(for: 1.0)
                let twoX = radius + usableWidth * PlaybackSpeedScale.fraction(for: 2.0)

                ZStack {
                    HStack {
                        scaleMarkButton("0.25×", target: 0.25)
                        Spacer()
                        scaleMarkButton("4×", target: 4.0)
                    }
                    scaleMarkButton("1×", target: 1.0)
                        .position(x: oneX, y: geo.size.height / 2)
                    scaleMarkButton("2×", target: 2.0)
                        .position(x: twoX, y: geo.size.height / 2)
                }
            }
            .frame(height: 14)
        }
    }

    private func scaleMarkButton(_ title: String, target: Double) -> some View {
        let isCurrent = abs(value - target) < 0.001
        return Button {
            onChange(target)
        } label: {
            Text(title)
                .font(.system(size: 10, weight: isCurrent ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(.white.opacity(isCurrent ? 0.92 : 0.48))
        }
        .buttonStyle(.plain)
    }
}

private extension View {
    func episodeButtonStyle(_ name: String) -> some View {
        #if LUMINO_RENDER_CHECKS
        buttonStyle(EpisodeTestButton(name: name))
        #else
        buttonStyle(.plain)
        #endif
    }
}
