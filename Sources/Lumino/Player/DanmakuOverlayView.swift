import SwiftUI
import AppKit
import QuartzCore
import CoreText

/// One small batch of glyphs in flight. Only cache lookups, font selection and
/// layer updates happen on MainActor. Style changes invalidate the whole cache.
@MainActor
final class DanmakuSpriteCache {
    final class Sprite {
        let image: CGImage
        let scale: CGFloat
        let pointSize: CGSize

        init(image: CGImage, scale: CGFloat, pointSize: CGSize) {
            self.image = image
            self.scale = scale
            self.pointSize = pointSize
        }
    }

    private let cache: NSCache<NSString, Sprite> = {
        let c = NSCache<NSString, Sprite>()
        c.countLimit = 280
        c.totalCostLimit = 28 * 1024 * 1024
        return c
    }()
    private var pending: [String: DanmakuComment] = [:]
    private var rejected = Set<String>()
    private var worker: Task<Void, Never>?
    static let batchLimit = 8

    deinit { worker?.cancel() }

    func cancelPending() {
        worker?.cancel()
        worker = nil
        pending.removeAll(keepingCapacity: true)
    }

    func clear() {
        cancelPending()
        cache.removeAllObjects()
        rejected.removeAll()
    }

    func sprite(for comment: DanmakuComment) -> Sprite? {
        let key = "\(comment.colorHex):\(comment.text)"
        if let hit = cache.object(forKey: key as NSString) { return hit }
        if worker == nil, pending.count < Self.batchLimit, !rejected.contains(key) {
            pending[key] = comment
        }
        return nil
    }

    func renderPending(
        fontName: String, fontSize: CGFloat, weight: DanmakuFontWeight, scale: CGFloat,
        completion: @escaping @MainActor () -> Void
    ) {
        guard worker == nil, !pending.isEmpty else { return }
        let batch = pending
        pending = [:]
        let font = FontCatalog.nsFont(familyName: fontName, size: fontSize, weight: weight) as CTFont
        worker = Task.detached(priority: .userInitiated) { [weak self] in
            var results: [(String, Sprite?)] = []
            var bytes = 0
            for (key, comment) in batch {
                guard !Task.isCancelled else { return }
                let sprite = Self.renderSprite(text: comment.text, colorHex: comment.colorHex, font: font, scale: scale)
                results.append((key, sprite))
                if let sprite {
                    bytes += sprite.image.bytesPerRow * sprite.image.height
                    if bytes >= 4 * 1024 * 1024 { break }
                }
            }
            await self?.finish(results, completion: completion)
        }
    }

    private func finish(_ results: [(String, Sprite?)], completion: @MainActor () -> Void) {
        guard !Task.isCancelled else { return }
        worker = nil
        for (key, sprite) in results {
            if let sprite {
                cache.setObject(sprite, forKey: key as NSString, cost: sprite.image.bytesPerRow * sprite.image.height)
            } else {
                // Don't continually retry a non-renderable line while paused.
                rejected.insert(key)
            }
        }
        completion()
    }

    nonisolated private static func renderSprite(
        text: String, colorHex: UInt32, font: CTFont, scale: CGFloat
    ) -> Sprite? {
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ])
        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        guard width > 0.5, ascent + descent > 0.5 else { return nil }
        let size = CGSize(width: min(2200, ceil(width) + 6), height: min(200, ceil(ascent + descent + leading) + 6))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: Int(ceil(size.width * scale)), height: Int(ceil(size.height * scale)),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.setShouldAntialias(true)
        ctx.textMatrix = .identity
        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 0.84)
        ctx.textPosition = CGPoint(x: 4.2, y: descent + 1.8)
        CTLineDraw(line, ctx)
        ctx.setFillColor(red: CGFloat((colorHex >> 16) & 255) / 255, green: CGFloat((colorHex >> 8) & 255) / 255,
                         blue: CGFloat(colorHex & 255) / 255, alpha: 1.0)
        ctx.textPosition = CGPoint(x: 3, y: descent + 3)
        CTLineDraw(line, ctx)
        guard let image = ctx.makeImage() else { return nil }
        return Sprite(image: image, scale: scale, pointSize: size)
    }
}

/// Smooth, strictly monotonic speed-normalized PLL media clock for VSync-locked danmaku scrolling.
/// Absorbs periodic mpv time-pos jitter, speed-change audio buffer flushes, and post-seek A/V settle
/// via smooth bounded rate adjustment instead of freezing abruptly or teleporting forward.
struct DanmakuSmoothClock {
    private(set) var anchorMediaTime: Double = 0
    private(set) var anchorWallTime: CFTimeInterval = 0
    private(set) var displayMediaTime: Double = 0
    private(set) var lastSampleWallTime: CFTimeInterval = 0
    private(set) var isPlaying: Bool = false
    private(set) var isBuffering: Bool = false
    private(set) var speed: Double = 1.0

    private var timelineID: UInt64 = 0
    private var hasInitialized = false
    private static let maxExtrapolation = 0.6

    func isStale(at wallTime: CFTimeInterval) -> Bool {
        hasInitialized && wallTime - anchorWallTime >= Self.maxExtrapolation
    }

    private var lastInputMediaTime: Double = .nan

    mutating func sync(
        mediaTime: Double,
        isPlaying: Bool,
        isBuffering: Bool,
        speed: Double,
        wallTime: CFTimeInterval,
        mediaWallTime: CFTimeInterval? = nil,
        timelineID: UInt64 = 0
    ) {
        let safeSpeed = max(0.1, min(8.0, speed))
        let wasActive = hasInitialized && self.isPlaying && !self.isBuffering
        let stateChanged = (isPlaying != self.isPlaying)
            || (isBuffering != self.isBuffering)
            || abs(safeSpeed - self.speed) > 0.001
        let reset = !hasInitialized || timelineID != self.timelineID
        let timeChanged = reset || abs(mediaTime - lastInputMediaTime) > 1e-6

        // Ignore unrelated SwiftUI re-renders (e.g. HUD visibility toggles) when playback state & mediaTime haven't changed
        guard timeChanged || stateChanged else { return }

        let effectiveMediaWall: CFTimeInterval
        if let mediaWallTime, mediaWallTime > 0, mediaWallTime <= wallTime, wallTime - mediaWallTime < 0.5 {
            effectiveMediaWall = mediaWallTime
        } else {
            effectiveMediaWall = wallTime
        }

        if reset {
            hasInitialized = true
            self.timelineID = timelineID
            lastInputMediaTime = mediaTime
            self.isPlaying = isPlaying
            self.isBuffering = isBuffering
            self.speed = safeSpeed
            anchorMediaTime = mediaTime
            anchorWallTime = effectiveMediaWall
            displayMediaTime = mediaTime
            lastSampleWallTime = wallTime
            return
        }

        // Carry the existing anchor forward using the OLD speed before applying a speed/state change,
        // so a state-only update with a stale mediaTime never rewinds the clock anchor.
        let carriedAnchor: Double
        if wasActive {
            let oldElapsed = max(0, min(Self.maxExtrapolation, wallTime - anchorWallTime))
            carriedAnchor = anchorMediaTime + oldElapsed * self.speed
        } else {
            carriedAnchor = max(anchorMediaTime, displayMediaTime)
        }

        self.timelineID = timelineID
        self.isPlaying = isPlaying
        self.isBuffering = isBuffering
        self.speed = safeSpeed

        if timeChanged {
            lastInputMediaTime = mediaTime
            anchorMediaTime = mediaTime
            anchorWallTime = effectiveMediaWall
        } else {
            anchorMediaTime = max(mediaTime, carriedAnchor)
            anchorWallTime = wallTime
        }

        if !isPlaying || isBuffering {
            lastSampleWallTime = max(lastSampleWallTime, wallTime)
        } else if !wasActive {
            // Rebase sample wall time when resuming from pause/buffering so first frame never integrates a huge dt.
            lastSampleWallTime = wallTime
        }
    }

    /// Re-aligns displayMediaTime directly to the live anchor ONLY when no danmaku layers are visible on screen
    /// (e.g. waking up after an empty danmaku gap so entering comments appear right on time).
    mutating func realignWhenHidden(at wallTime: CFTimeInterval) {
        guard hasInitialized else { return }
        if !isPlaying || isBuffering {
            displayMediaTime = lastInputMediaTime
            lastSampleWallTime = wallTime
            return
        }
        let anchorElapsed = max(0, min(Self.maxExtrapolation, wallTime - anchorWallTime))
        let target = anchorMediaTime + anchorElapsed * speed
        displayMediaTime = max(displayMediaTime, target)
        lastSampleWallTime = wallTime
    }

    /// Rebases `lastSampleWallTime` when waking a paused display link while layers are already visible.
    mutating func rebaseSampleWall(at wallTime: CFTimeInterval) {
        guard hasInitialized else { return }
        lastSampleWallTime = max(lastSampleWallTime, wallTime)
    }

    mutating func sample(at wallTime: CFTimeInterval) -> Double {
        guard hasInitialized else { return 0 }
        guard isPlaying, !isBuffering else { return displayMediaTime }

        let anchorElapsed = max(0, min(Self.maxExtrapolation, wallTime - anchorWallTime))
        let target = anchorMediaTime + anchorElapsed * speed
        let rawDt = wallTime - lastSampleWallTime
        lastSampleWallTime = max(lastSampleWallTime, wallTime)

        guard rawDt > 0 else { return displayMediaTime }
        // Cap per-frame integration dt so waking from a brief pause/hitch never causes a single-frame teleport.
        let dt = min(rawDt, 0.05)

        // Normalize phase error into wall-clock seconds so response stays smooth across 0.25x–4.00x speeds.
        let errorWall = (target - displayMediaTime) / speed

        // Only hard-snap on extreme unflagged divergence (> 3.0s wall-equivalent); layers are recycled in renderFrame.
        if errorWall > 3.0 {
            displayMediaTime = target
            return displayMediaTime
        }

        let rateFactor: Double
        if errorWall >= 0 {
            if errorWall <= 0.08 {
                rateFactor = 1.0 + errorWall
            } else {
                rateFactor = min(1.38, 1.08 + (errorWall - 0.08) * 0.50)
            }
        } else {
            let aheadWall = -errorWall
            if aheadWall <= 0.08 {
                rateFactor = 1.0 - aheadWall
            } else if aheadWall <= 0.45 {
                rateFactor = 0.92 - ((aheadWall - 0.08) / 0.37) * 0.62
            } else if aheadWall <= 0.60 {
                rateFactor = 0.30 * (1.0 - (aheadWall - 0.45) / 0.15)
            } else {
                rateFactor = 0.0
            }
        }

        let limit = anchorMediaTime + Self.maxExtrapolation * speed
        let advanced = displayMediaTime + dt * speed * rateFactor
        displayMediaTime = max(displayMediaTime, min(limit, advanced))
        return displayMediaTime
    }
}

/// Weak trampoline preventing CADisplayLink -> NSView retain cycles.
@MainActor
private final class DanmakuDisplayLinkProxy: NSObject {
    weak var owner: DanmakuLayerHostView?

    init(owner: DanmakuLayerHostView) {
        self.owner = owner
    }

    @objc func onTick(_ link: CADisplayLink) {
        owner?.handleDisplayLinkTick(link)
    }
}

/// Hardware-VSync-driven Core Animation danmaku surface.
/// Uses NSView.displayLink (CADisplayLink) + pooled CALayers so danmaku glides at exact native
/// refresh rate (60Hz on Air / 120Hz on ProMotion) with zero SwiftUI diffing overhead.
@MainActor
final class DanmakuLayerHostView: NSView {
    private static let disabledLayerActions: [String: CAAction] = [
        "position": NSNull(),
        "bounds": NSNull(),
        "frame": NSNull(),
        "opacity": NSNull(),
        "contents": NSNull(),
        "contentsScale": NSNull(),
        "anchorPoint": NSNull(),
        "hidden": NSNull(),
        "sublayers": NSNull(),
        "onOrderIn": NSNull(),
        "onOrderOut": NSNull()
    ]

    private struct ActiveLayerEntry {
        let layer: CALayer
        let pointSize: CGSize
    }

    private let rootLayer = CALayer()
    private let spriteCache = DanmakuSpriteCache()
    private var clock = DanmakuSmoothClock()
    private var timelineID: UInt64 = 0
    private var lastTime = Double.nan
    private var lastRenderedMediaTime = Double.nan
    private var lastPrewarmWallTime = 0.0

    private var prepared: PreparedDanmaku = .empty
    private var preparedVersion: UInt64 = 0
    private var settings: DanmakuSettings = DanmakuSettings()
    private var hudVisible: Bool = false
    private var hasActiveWindow: Bool = false
    private var styleSignature: String = ""
    private var lastReportedBoundsSize: CGSize = .zero

    private var activeLayers: [Int: ActiveLayerEntry] = [:]
    private var recycledLayers: [CALayer] = []
    private let maxRecycledPoolSize = 160

    private var displayLink: CADisplayLink?
    private var screenObserver: NSObjectProtocol?

    var onBoundsSizeChange: ((CGSize) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        rootLayer.isOpaque = false
        rootLayer.backgroundColor = nil
        rootLayer.masksToBounds = true
        rootLayer.isGeometryFlipped = false
        rootLayer.actions = Self.disabledLayerActions
        wantsLayer = true
    }

    override func makeBackingLayer() -> CALayer {
        rootLayer
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        displayLink?.invalidate()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rootLayer.frame = bounds
        CATransaction.commit()

        let newSize = bounds.size
        if newSize.width > 40, newSize.height > 40 {
            if abs(newSize.width - lastReportedBoundsSize.width) > 16 || abs(newSize.height - lastReportedBoundsSize.height) > 16 {
                lastReportedBoundsSize = newSize
                let callback = onBoundsSizeChange
                DispatchQueue.main.async {
                    callback?(newSize)
                }
            }
            renderFrame(atWallTime: CACurrentMediaTime())
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            tearDownDisplayLink()
            removeScreenObserver()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeScreenObserver()
        if let window {
            rebuildDisplayLink()
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleScreenChange()
                }
            }
            renderFrame(atWallTime: CACurrentMediaTime())
        } else {
            tearDownDisplayLink()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        handleScreenChange()
    }

    func tearDown() {
        tearDownDisplayLink()
        removeScreenObserver()
        recycleAllActiveLayers()
        for layer in recycledLayers {
            layer.removeFromSuperlayer()
        }
        recycledLayers.removeAll()
        spriteCache.clear()
    }

    func update(
        prepared: PreparedDanmaku,
        preparedVersion: UInt64,
        currentTime: Double,
        currentTimeWallTime: CFTimeInterval = 0,
        isPlaying: Bool,
        isBuffering: Bool,
        speed: Double,
        settings: DanmakuSettings,
        hudVisible: Bool,
        timelineID: UInt64
    ) {
        let nowWall = CACurrentMediaTime()
        let prevPreparedVersion = self.preparedVersion
        let prevHudVisible = self.hudVisible
        let prevSettings = self.settings
        let timelineChanged = self.timelineID != timelineID
        let clockChanged = timelineChanged || lastTime != currentTime || clock.isPlaying != isPlaying ||
            clock.isBuffering != isBuffering || clock.speed != speed
        let wasPaused = displayLink?.isPaused ?? true
        self.timelineID = timelineID
        lastTime = currentTime

        self.prepared = prepared
        self.preparedVersion = preparedVersion
        self.settings = settings
        self.hudVisible = hudVisible

        let scale = currentBackingScale
        let fontSize = CGFloat(max(14, min(42, settings.fontSize)))
        let newStyleSig = "\(settings.fontName)|\(Int((fontSize * 2).rounded()))|\(settings.fontWeight.rawValue)|\(Int((scale * 10).rounded()))"
        let styleChanged = (newStyleSig != styleSignature)
        if styleChanged {
            styleSignature = newStyleSig
            spriteCache.clear()
            recycleAllActiveLayers()
        } else if prevPreparedVersion != preparedVersion || timelineChanged {
            spriteCache.cancelPending()
            recycleAllActiveLayers()
        } else if settings != prevSettings {
            spriteCache.cancelPending()
        }

        clock.sync(
            mediaTime: currentTime,
            isPlaying: isPlaying,
            isBuffering: isBuffering,
            speed: speed,
            wallTime: nowWall,
            mediaWallTime: currentTimeWallTime > 0 ? currentTimeWallTime : nil,
            timelineID: timelineID
        )

        updateActiveWindowFlag(at: max(currentTime, clock.displayMediaTime))
        if wasPaused && hasActiveWindow {
            if activeLayers.isEmpty {
                clock.realignWhenHidden(at: nowWall)
            } else {
                clock.rebaseSampleWall(at: nowWall)
            }
        }
        updateDisplayLinkPauseState()

        // Immediately draw on paused scrub, HUD move, settings edit, or layout refresh
        if (shouldPauseDisplayLink && clockChanged) || timelineChanged || styleChanged ||
            prevPreparedVersion != preparedVersion || prevHudVisible != hudVisible || prevSettings != settings {
            renderFrame(atWallTime: nowWall)
        }
    }

    private var currentBackingScale: CGFloat {
        let raw = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        return max(1.0, min(3.0, raw))
    }

    private var anyModeEnabled: Bool {
        settings.allowScroll || settings.allowTop || settings.allowBottom
    }

    private var shouldPauseDisplayLink: Bool {
        !settings.enabled
            || !anyModeEnabled
            || !clock.isPlaying
            || clock.isBuffering
            || clock.isStale(at: CACurrentMediaTime())
            || prepared.items.isEmpty
            || !hasActiveWindow
    }

    private func updateActiveWindowFlag(at mediaTime: Double) {
        guard settings.enabled, anyModeEnabled, !prepared.items.isEmpty else {
            hasActiveWindow = false
            return
        }
        hasActiveWindow = prepared.hasActiveWindow(at: mediaTime + settings.timeOffset, settings: settings)
    }

    private func handleScreenChange() {
        let scale = currentBackingScale
        let fontSize = CGFloat(max(14, min(42, settings.fontSize)))
        let newStyleSig = "\(settings.fontName)|\(Int((fontSize * 2).rounded()))|\(settings.fontWeight.rawValue)|\(Int((scale * 10).rounded()))"
        if newStyleSig != styleSignature {
            styleSignature = newStyleSig
            spriteCache.clear()
            recycleAllActiveLayers()
        }
        if window != nil {
            rebuildDisplayLink()
            renderFrame(atWallTime: CACurrentMediaTime())
        }
    }

    private func rebuildDisplayLink() {
        tearDownDisplayLink()
        guard window != nil else { return }
        let proxy = DanmakuDisplayLinkProxy(owner: self)
        let link = self.displayLink(target: proxy, selector: #selector(DanmakuDisplayLinkProxy.onTick(_:)))
        link.isPaused = shouldPauseDisplayLink
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func tearDownDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func removeScreenObserver() {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
    }

    private func updateDisplayLinkPauseState() {
        if displayLink == nil, window != nil {
            rebuildDisplayLink()
        }
        displayLink?.isPaused = shouldPauseDisplayLink
    }

    fileprivate func handleDisplayLinkTick(_ link: CADisplayLink) {
        let nowWall = CACurrentMediaTime()
        let target = link.targetTimestamp
        // Lock animation math to hardware display scanout timestamp for jitter-free motion
        let renderWall = (target > 0 && abs(target - nowWall) < 0.15) ? target : nowWall
        renderFrame(atWallTime: renderWall)
        if clock.isStale(at: renderWall) { link.isPaused = true }
    }

    private func obtainPooledLayer() -> CALayer {
        if let reused = recycledLayers.popLast() {
            reused.isHidden = false
            return reused
        }
        let layer = CALayer()
        layer.isOpaque = false
        layer.backgroundColor = nil
        layer.actions = Self.disabledLayerActions
        rootLayer.addSublayer(layer)
        return layer
    }

    private func recycleLayer(_ layer: CALayer) {
        layer.isHidden = true
        layer.contents = nil
        if recycledLayers.count < maxRecycledPoolSize {
            recycledLayers.append(layer)
        } else {
            layer.removeFromSuperlayer()
        }
    }

    private func recycleAllActiveLayers() {
        lastRenderedMediaTime = .nan
        guard !activeLayers.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for entry in activeLayers.values {
            recycleLayer(entry.layer)
        }
        activeLayers.removeAll(keepingCapacity: true)
        CATransaction.commit()
    }

    private func renderFrame(atWallTime wallTime: CFTimeInterval) {
        let size = bounds.size
        guard hasActiveWindow, size.width > 40, size.height > 40 else {
            recycleAllActiveLayers()
            return
        }

        let now = clock.sample(at: wallTime) + settings.timeOffset
        if lastRenderedMediaTime.isFinite && abs(now - lastRenderedMediaTime) > 2.5 {
            recycleAllActiveLayers()
        }
        lastRenderedMediaTime = now
        let scrollDur = max(3.0, settings.duration)
        let fixedDur: Double = 4.2
        let maxWindow = max(scrollDur, fixedDur)

        let lowerTime = now - maxWindow
        let startIdx = prepared.firstIndex(afterOrEqual: lowerTime)
        guard startIdx < prepared.items.count else {
            recycleAllActiveLayers()
            return
        }

        let endIdx = prepared.firstIndex(after: now)
        let fontSize = CGFloat(max(14, min(42, settings.fontSize)))
        let lineHeight = fontSize * 1.32
        let opacityFloat = Float(max(0.1, min(1.0, settings.opacity)))
        let scale = currentBackingScale

        defer {
            // Fill only spare batch slots, and only for the imminent animation window.
            if !shouldPauseDisplayLink, wallTime - lastPrewarmWallTime >= 0.075 {
                lastPrewarmWallTime = wallTime
                for item in prepared.items[endIdx...].prefix(DanmakuSpriteCache.batchLimit) {
                    if item.comment.time > now + 0.3 * clock.speed { break }
                    if settings.allows(item.comment.mode) { _ = spriteCache.sprite(for: item.comment) }
                }
            }
            spriteCache.renderPending(fontName: settings.fontName, fontSize: fontSize, weight: settings.fontWeight,
                                      scale: scale) { [weak self] in
                // A paused or stale display link won't tick to present completed sprites.
                guard let self, self.displayLink?.isPaused == true else { return }
                self.renderFrame(atWallTime: CACurrentMediaTime())
            }
        }
        guard endIdx > startIdx else {
            recycleAllActiveLayers()
            return
        }

        let maxDrawCount = 120
        let sliceStart = max(startIdx, endIdx - maxDrawCount * 2)
        var drawnCount = 0
        var visibleIndices = Set<Int>()
        visibleIndices.reserveCapacity(min(maxDrawCount, endIdx - sliceStart))

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        for idx in stride(from: endIdx - 1, through: sliceStart, by: -1) {
            let item = prepared.items[idx]
            let elapsed = now - item.comment.time
            if elapsed < 0 { continue }

            let modeAllowed: Bool
            let topY: CGFloat
            let anchor: CGPoint

            switch item.comment.mode {
            case .scroll:
                modeAllowed = settings.allowScroll && elapsed <= scrollDur
                topY = 14 + CGFloat(item.lane) * lineHeight
                anchor = CGPoint(x: 0.0, y: 1.0)
                if topY + lineHeight > size.height { continue }

            case .top:
                modeAllowed = settings.allowTop && elapsed <= fixedDur
                topY = 14 + CGFloat(item.lane) * lineHeight
                anchor = CGPoint(x: 0.5, y: 1.0)
                if topY + lineHeight > size.height { continue }

            case .bottom:
                modeAllowed = settings.allowBottom && elapsed <= fixedDur
                let row = DanmakuOverlayView.bottomRow(size.height, lineHeight, hudVisible) - item.lane
                topY = 14 + CGFloat(row) * lineHeight
                anchor = CGPoint(x: 0.5, y: 1.0)
                if topY < 14 { continue }
            }

            guard modeAllowed else { continue }

            if drawnCount >= maxDrawCount { break }
            drawnCount += 1
            let entry: ActiveLayerEntry
            if let existing = activeLayers[idx] {
                entry = existing
            } else {
                guard let sprite = spriteCache.sprite(for: item.comment) else { continue }
                let layer = obtainPooledLayer()
                layer.contents = sprite.image
                layer.contentsScale = sprite.scale
                layer.bounds = CGRect(origin: .zero, size: sprite.pointSize)
                layer.anchorPoint = anchor
                layer.opacity = opacityFloat
                let created = ActiveLayerEntry(layer: layer, pointSize: sprite.pointSize)
                activeLayers[idx] = created
                entry = created
            }

            let xPos: CGFloat
            switch item.comment.mode {
            case .scroll:
                let travelWidth = max(item.estimatedWidth(fontSize: fontSize), entry.pointSize.width)
                let totalDistance = size.width + travelWidth
                let progress = elapsed / scrollDur
                xPos = size.width - CGFloat(progress) * totalDistance
            case .top, .bottom:
                xPos = size.width * 0.5
            }

            let layerY = size.height - topY
            entry.layer.position = CGPoint(x: xPos, y: layerY)
            if abs(entry.layer.opacity - opacityFloat) > 0.005 {
                entry.layer.opacity = opacityFloat
            }

            visibleIndices.insert(idx)
        }

        if activeLayers.count > visibleIndices.count {
            var exited: [Int] = []
            exited.reserveCapacity(activeLayers.count - visibleIndices.count)
            for key in activeLayers.keys where !visibleIndices.contains(key) {
                exited.append(key)
            }
            for key in exited {
                if let removed = activeLayers.removeValue(forKey: key) {
                    recycleLayer(removed.layer)
                }
            }
        }

        CATransaction.commit()
    }
}

private struct DanmakuLayerRepresentable: NSViewRepresentable {
    let prepared: PreparedDanmaku
    let preparedVersion: UInt64
    let currentTime: Double
    let currentTimeWallTime: CFTimeInterval
    let isPlaying: Bool
    let isBuffering: Bool
    let speed: Double
    let settings: DanmakuSettings
    let hudVisible: Bool
    let timelineID: UInt64
    let onBoundsSizeChange: (CGSize) -> Void

    func makeNSView(context: Context) -> DanmakuLayerHostView {
        let view = DanmakuLayerHostView(frame: .zero)
        view.onBoundsSizeChange = onBoundsSizeChange
        return view
    }

    func updateNSView(_ nsView: DanmakuLayerHostView, context: Context) {
        nsView.onBoundsSizeChange = onBoundsSizeChange
        nsView.update(
            prepared: prepared,
            preparedVersion: preparedVersion,
            currentTime: currentTime,
            currentTimeWallTime: currentTimeWallTime,
            isPlaying: isPlaying,
            isBuffering: isBuffering,
            speed: speed,
            settings: settings,
            hudVisible: hudVisible,
            timelineID: timelineID
        )
    }

    static func dismantleNSView(_ nsView: DanmakuLayerHostView, coordinator: ()) {
        nsView.tearDown()
    }
}

struct DanmakuOverlayView: View {
    let comments: [DanmakuComment]
    let currentTime: Double
    var currentTimeWallTime: CFTimeInterval = 0
    let isPlaying: Bool
    let isBuffering: Bool
    let speed: Double
    let settings: DanmakuSettings
    var hudVisible: Bool = false
    var timelineID: UInt64 = 0

    @State private var canvasSize: CGSize = CGSize(width: 1280, height: 720)
    @State private var filteredStage: [FilteredDanmaku] = []
    @State private var prepared: PreparedDanmaku = .empty
    @State private var preparedVersion: UInt64 = 0

    @State private var filterVersion: UInt64 = 0
    @State private var layoutVersion: UInt64 = 0
    @State private var layoutSettings: (font: CGFloat, duration: Double, area: CGFloat) = (22, 9, 0.75)
    @State private var filterTask: Task<Void, Never>?
    @State private var layoutTask: Task<Void, Never>?

    var body: some View {
        DanmakuLayerRepresentable(
            prepared: prepared,
            preparedVersion: preparedVersion,
            currentTime: currentTime,
            currentTimeWallTime: currentTimeWallTime,
            isPlaying: isPlaying,
            isBuffering: isBuffering,
            speed: speed,
            settings: settings,
            hudVisible: hudVisible,
            timelineID: timelineID,
            onBoundsSizeChange: { newSize in
                guard newSize.width > 40, newSize.height > 40 else { return }
                if abs(newSize.width - canvasSize.width) > 16 || abs(newSize.height - canvasSize.height) > 16 {
                    canvasSize = newSize
                    scheduleLayout(debounceMs: 160)
                }
            }
        )
        .allowsHitTesting(false)
        .onChange(of: settings.fontSize) { _, _ in
            scheduleLayout(debounceMs: 130)
        }
        .onChange(of: settings.duration) { _, _ in
            scheduleLayout(debounceMs: 130)
        }
        .onChange(of: settings.area) { _, _ in
            scheduleLayout(debounceMs: 80)
        }
        .onChange(of: [settings.allowScroll, settings.allowTop, settings.allowBottom]) { _, _ in
            scheduleLayout(debounceMs: 0)
        }
        .onChange(of: comments) { _, _ in
            scheduleFilterAndLayout(immediate: true)
        }
        .onChange(of: settings.keywordBlacklist) { _, _ in
            scheduleFilterAndLayout(immediate: false)
        }
        .onChange(of: settings.regexBlacklist) { _, _ in
            scheduleFilterAndLayout(immediate: false)
        }
        .onAppear {
            scheduleFilterAndLayout(immediate: true)
        }
        .onDisappear {
            filterVersion &+= 1
            layoutVersion &+= 1
            filterTask?.cancel()
            layoutTask?.cancel()
        }
    }

    // MARK: - Two-Stage Background Preprocessing (P1-14, P2-02)

    private func snapshotLayout() {
        layoutSettings = (CGFloat(max(14, min(42, settings.fontSize))), max(3, settings.duration), settings.area.ratio)
    }

    private func scheduleFilterAndLayout(immediate: Bool) {
        filterVersion &+= 1
        layoutVersion &+= 1
        let version = filterVersion
        filterTask?.cancel()
        layoutTask?.cancel()
        snapshotLayout()
        // Keep the rendered layout, never reuse an older filter result for a new generation.
        filteredStage = []
        let raw = comments
        guard !raw.isEmpty else {
            prepared = .empty
            preparedVersion &+= 1
            return
        }
        // Keep the existing prepared layout on screen while filtering/laying out non-empty
        // updates (e.g. progressive segmented batches or blacklist edits) so danmaku never
        // flashes blank mid-playback.
        let keywords = settings.keywordBlacklist
        let patterns = settings.regexBlacklist
        filterTask = Task { @MainActor in
            if !immediate { try? await Task.sleep(nanoseconds: 120_000_000) }
            guard !Task.isCancelled, version == filterVersion else { return }
            let worker = Task.detached(priority: .userInitiated) {
                Self.runFilterStage(comments: raw, keywords: keywords, regexPatterns: patterns)
            }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, version == filterVersion else { return }
            filteredStage = result
            // Empty results also revoke any layout scheduled during the debounce interval.
            enqueueLayout(debounceMs: 0)
        }
    }

    private func scheduleLayout(debounceMs: UInt64) {
        snapshotLayout()
        guard !filteredStage.isEmpty else { return }
        enqueueLayout(debounceMs: debounceMs)
    }

    private func enqueueLayout(debounceMs: UInt64) {
        layoutTask?.cancel()
        layoutVersion &+= 1
        let version = layoutVersion
        let source = filterVersion
        let filtered = filteredStage
        guard !filtered.isEmpty else {
            prepared = .empty
            preparedVersion &+= 1
            return
        }
        let size = canvasSize
        let style = layoutSettings
        let modes = (settings.allowScroll, settings.allowTop, settings.allowBottom)
        layoutTask = Task { @MainActor in
            if debounceMs > 0 { try? await Task.sleep(nanoseconds: debounceMs * 1_000_000) }
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .userInitiated) {
                Self.runLayoutStage(filtered: filtered, canvasSize: size, fontSize: style.font,
                                    scrollDur: style.duration, areaRatio: style.area, modes: modes)
            }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, version == layoutVersion, source == filterVersion else { return }
            prepared = result
            preparedVersion &+= 1
        }
    }

    nonisolated static func runFilterStage(
        comments: [DanmakuComment],
        keywords: [String],
        regexPatterns: [String]
    ) -> [FilteredDanmaku] {
        let cleanKeywords = keywords.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let regexes = regexPatterns.prefix(64).compactMap { pattern -> NSRegularExpression? in
            let p = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !p.isEmpty, p.utf8.count <= 512 else { return nil }
            return try? NSRegularExpression(pattern: p, options: [.caseInsensitive])
        }

        var skippedPatterns = Set<Int>()
        var out: [FilteredDanmaku] = []
        out.reserveCapacity(comments.count)

        for c in comments {
            if Task.isCancelled { return [] }
            var blocked = false
            for kw in cleanKeywords where c.text.localizedCaseInsensitiveContains(kw) {
                blocked = true
                break
            }
            if blocked { continue }
            if !regexes.isEmpty {
                let range = NSRange(c.text.startIndex..<c.text.endIndex, in: c.text)
                for (idx, re) in regexes.enumerated() where !skippedPatterns.contains(idx) {
                    let start = DispatchTime.now().uptimeNanoseconds
                    var matched = false
                    var expired = false
                    re.enumerateMatches(in: c.text, options: .reportProgress, range: range) { result, _, stop in
                        if result != nil {
                            matched = true
                            stop.pointee = true
                        } else if Task.isCancelled || DispatchTime.now().uptimeNanoseconds - start > 5_000_000 {
                            expired = true
                            stop.pointee = true
                        }
                    }
                    if expired { skippedPatterns.insert(idx) }
                    if matched { blocked = true; break }
                }
            }
            if blocked { continue }
            out.append(FilteredDanmaku(comment: c, unitLength: PreparedItem.computeUnitLength(c.text)))
        }
        return out
    }

    /// Assigns real non-aliased lanes based on actual canvas dimensions and catches both entry overlap and faster-tail overtake (P2-02).
    nonisolated static func bottomRow(_ height: CGFloat, _ lineHeight: CGFloat, _ hud: Bool) -> Int {
        Int(floor((height - 14 - (hud ? 120 : 38)) / lineHeight)) - 1
    }

    nonisolated static func runLayoutStage(
        filtered: [FilteredDanmaku],
        canvasSize: CGSize,
        fontSize: CGFloat,
        scrollDur: Double,
        areaRatio: CGFloat,
        modes: (scroll: Bool, top: Bool, bottom: Bool) = (true, true, true)
    ) -> PreparedDanmaku {
        let width = max(320, canvasSize.width)
        let height = max(240, canvasSize.height)
        let lineHeight = fontSize * 1.32
        let usableHeight = max(lineHeight, (height - 28) * areaRatio)
        let laneCount = max(1, Int(usableHeight / lineHeight))
        let fixedDur: Double = 4.2

        var scrollEntryFreeAt = Array(repeating: -10000.0, count: laneCount)
        var scrollExitAt = Array(repeating: -10000.0, count: laneCount)
        var topFreeAt = Array(repeating: -10000.0, count: laneCount)
        var bottomFreeAt = Array(repeating: -10000.0, count: laneCount)
        // Reserve both HUD positions without re-laying out the entire video on mouse movement.
        let bottom = bottomRow(height, lineHeight, false)
        let lifted = bottomRow(height, lineHeight, true)
        var fixedBottomUntil = Array(repeating: -10000.0, count: laneCount)

        var out: [PreparedItem] = []
        out.reserveCapacity(filtered.count)

        for entry in filtered {
            if Task.isCancelled { return .empty }
            let c = entry.comment
            let estW = entry.unitLength * fontSize + 18
            let chosenLane: Int

            switch c.mode {
            case .scroll:
                guard modes.scroll else { continue }
                let travelToLeftEdge = Double(width / (width + estW)) * scrollDur
                let entryClearDelay = Double(estW / (width + estW)) * scrollDur + 0.30

                guard let free = (0..<laneCount).first(where: { lane in
                    c.time >= topFreeAt[lane] && c.time >= fixedBottomUntil[lane]
                        && c.time >= scrollEntryFreeAt[lane] && (c.time + travelToLeftEdge) >= scrollExitAt[lane]
                }) else { continue }
                chosenLane = free
                scrollEntryFreeAt[chosenLane] = c.time + entryClearDelay
                scrollExitAt[chosenLane] = c.time + scrollDur

            case .top:
                guard modes.top, let free = topFreeAt.indices.first(where: {
                    c.time >= topFreeAt[$0] && c.time >= scrollExitAt[$0] && c.time >= fixedBottomUntil[$0]
                }) else { continue }
                chosenLane = free
                topFreeAt[chosenLane] = c.time + fixedDur

            case .bottom:
                guard modes.bottom else { continue }
                func available(_ row: Int) -> Bool {
                    !topFreeAt.indices.contains(row) || (c.time >= topFreeAt[row] && c.time >= scrollExitAt[row])
                }
                guard let free = bottomFreeAt.indices.first(where: {
                    $0 <= bottom && c.time >= bottomFreeAt[$0] && available(bottom - $0) && available(lifted - $0)
                }) else { continue }
                for row in [bottom - free, lifted - free] where fixedBottomUntil.indices.contains(row) {
                    fixedBottomUntil[row] = c.time + fixedDur
                }
                chosenLane = free
                bottomFreeAt[chosenLane] = c.time + fixedDur
            }

            out.append(PreparedItem(comment: c, unitLength: entry.unitLength, lane: chosenLane))
        }

        return PreparedDanmaku(items: out)
    }
}

struct FilteredDanmaku {
    let comment: DanmakuComment
    let unitLength: CGFloat
}

struct PreparedItem {
    let comment: DanmakuComment
    let unitLength: CGFloat
    let lane: Int

    static func computeUnitLength(_ text: String) -> CGFloat {
        var weight: CGFloat = 0
        for scalar in text.unicodeScalars {
            if scalar.value > 127 {
                weight += 1.02
            } else {
                weight += 0.58
            }
        }
        return max(1.0, weight)
    }

    func estimatedWidth(fontSize: CGFloat) -> CGFloat {
        unitLength * fontSize + 12
    }
}

private extension DanmakuSettings {
    func allows(_ mode: DanmakuMode) -> Bool {
        switch mode {
        case .scroll: return allowScroll
        case .top: return allowTop
        case .bottom: return allowBottom
        }
    }
}

struct PreparedDanmaku {
    let items: [PreparedItem]
    private let times: [DanmakuMode: [Double]]

    init(items: [PreparedItem]) {
        self.items = items
        var index: [DanmakuMode: [Double]] = [:]
        for item in items { index[item.comment.mode, default: []].append(item.comment.time) }
        times = index
    }

    func hasActiveWindow(at now: Double, settings: DanmakuSettings) -> Bool {
        for (mode, starts) in times where settings.allows(mode) {
            let lifetime = mode == .scroll ? max(3, settings.duration) : 4.2
            var low = 0, high = starts.count
            while low < high {
                let mid = (low + high) / 2
                if starts[mid] < now - lifetime - 0.35 { low = mid + 1 } else { high = mid }
            }
            if low < starts.count, starts[low] <= now + 1.2 { return true }
        }
        return false
    }

    func firstIndex(after targetTime: Double) -> Int {
        firstIndex(afterOrEqual: targetTime.nextUp)
    }

    static let empty = PreparedDanmaku(items: [])

    func firstIndex(afterOrEqual targetTime: Double) -> Int {
        var low = 0
        var high = items.count
        while low < high {
            let mid = (low + high) / 2
            if items[mid].comment.time < targetTime {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }
}
