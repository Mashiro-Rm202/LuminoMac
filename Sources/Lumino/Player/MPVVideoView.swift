import SwiftUI
import AppKit
import QuartzCore

/// Dedicated Metal surface layer for libmpv (vo=gpu-next + Vulkan/MoltenVK).
/// Key macOS HDR / EDR & MoltenVK safeguards:
/// 1. Ignores spurious 1x1 drawableSize mutations that cause resize flicker (mpv PR #13651).
/// 2. Commits `pixelFormat`, `colorspace`, `edrMetadata`, and `wantsExtendedDynamicRangeContent`
///    synchronously on the Main Thread inside a flushed `CATransaction` (since MoltenVK mutates
///    them on mpv's background VO pthread which has no RunLoop to auto-commit CA transactions).
/// 3. Automatically clears stale `edrMetadata` when using Display P3 Extended Linear EDR or SDR,
///    so macOS renders `[0.0 .. curEDR]` directly without double tone-mapping.
/// 4. Disables synchronous main-thread jumps immediately upon `invalidateForTeardown()` so
///    shutdown/app termination can never deadlock.
final class LuminoMetalLayer: CAMetalLayer {
    private let stateLock = NSLock()
    private var isInvalidated: Bool = false
    private var desiredEDR: Bool = false
    private var currentColorspaceName: CFString?

    #if LUMINO_RENDER_CHECKS
    // Only the isolated render suite reads pixels. Keep production drawables framebuffer-only.
    private var renderedTexture: MTLTexture?
    var testTexture: MTLTexture? { stateLock.withLock { renderedTexture } }
    override var framebufferOnly: Bool {
        get { false }
        set { super.framebufferOnly = false }
    }
    override func nextDrawable() -> CAMetalDrawable? {
        let drawable = super.nextDrawable()
        if let drawable {
            stateLock.withLock { renderedTexture = drawable.texture }
        }
        return drawable
    }
    #endif

    override init() {
        super.init()
        configureDefaults()
    }

    override init(layer: Any) {
        super.init(layer: layer)
        if let other = layer as? LuminoMetalLayer {
            let snap = other.stateLock.withLock { (other.desiredEDR, other.currentColorspaceName) }
            stateLock.withLock {
                desiredEDR = snap.0
                currentColorspaceName = snap.1
            }
        }
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureDefaults()
    }

    private func configureDefaults() {
        isOpaque = true
        framebufferOnly = true
        backgroundColor = NSColor.black.cgColor
        contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        actions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "frame": NSNull(),
            "contentsScale": NSNull(),
            "drawableSize": NSNull(),
            "colorspace": NSNull(),
            "edrMetadata": NSNull(),
            "wantsExtendedDynamicRangeContent": NSNull()
        ]
    }

    /// Called right before `mpv_terminate_destroy` so teardown never blocks waiting on the main thread.
    func invalidateForTeardown() {
        stateLock.withLock {
            isInvalidated = true
        }
    }

    private func runOnMainCommitted(_ body: () -> Void) {
        if Thread.isMainThread {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            body()
            CATransaction.commit()
            return
        }
        let invalidated = stateLock.withLock { isInvalidated }
        guard !invalidated else { return }
        DispatchQueue.main.sync {
            let stillInvalidated = self.stateLock.withLock { self.isInvalidated }
            guard !stillInvalidated else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            body()
            CATransaction.commit()
            CATransaction.flush()
        }
    }

    override var drawableSize: CGSize {
        get { super.drawableSize }
        set {
            if Int(newValue.width) > 1 && Int(newValue.height) > 1 {
                super.drawableSize = newValue
            }
        }
    }

    override var pixelFormat: MTLPixelFormat {
        get { super.pixelFormat }
        set {
            runOnMainCommitted {
                super.pixelFormat = newValue
            }
        }
    }

    override var colorspace: CGColorSpace? {
        get { super.colorspace }
        set {
            let name = newValue?.name
            stateLock.withLock { currentColorspaceName = name }
            runOnMainCommitted {
                super.colorspace = newValue
                // Linear float EDR (Display P3 / sRGB extended linear) & SDR must not carry
                // stale static PQ/HLG CAEDRMetadata, which would trigger Apple's 10,000-nit roll-off.
                let isStaticHDRTransfer = (name == CGColorSpace.itur_2100_PQ || name == CGColorSpace.itur_2100_HLG)
                if !isStaticHDRTransfer && super.edrMetadata != nil {
                    super.edrMetadata = nil
                }
            }
        }
    }

    override var edrMetadata: CAEDRMetadata? {
        get { super.edrMetadata }
        set {
            let csName = stateLock.withLock { currentColorspaceName }
            let isStaticHDRTransfer = (csName == CGColorSpace.itur_2100_PQ || csName == CGColorSpace.itur_2100_HLG)
            let effective: CAEDRMetadata? = isStaticHDRTransfer ? newValue : nil
            runOnMainCommitted {
                super.edrMetadata = effective
            }
        }
    }

    override var wantsExtendedDynamicRangeContent: Bool {
        get {
            if Thread.isMainThread {
                return super.wantsExtendedDynamicRangeContent
            }
            return stateLock.withLock { desiredEDR }
        }
        set {
            stateLock.withLock { desiredEDR = newValue }
            runOnMainCommitted {
                super.wantsExtendedDynamicRangeContent = newValue
            }
        }
    }
}

final class MPVMetalHostNSView: NSView {
    let metalLayer = LuminoMetalLayer()
    private(set) weak var controller: MPVController?
    private let enableHDRNativeOutput: Bool
    private var hasAttachedLayer: Bool = false
    private var lastPixelSize = CGSize.zero
    private var screenObservers: [NSObjectProtocol] = []
    private var edrPollTimer: Timer?

    init(controller: MPVController, enableHDRNativeOutput: Bool) {
        self.controller = controller
        self.enableHDRNativeOutput = enableHDRNativeOutput
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        installScreenObservers()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        edrPollTimer?.invalidate()
        edrPollTimer = nil
        for token in screenObservers {
            NotificationCenter.default.removeObserver(token)
        }
        screenObservers.removeAll()
    }

    override func makeBackingLayer() -> CALayer {
        metalLayer
    }

    /// Video surface stays strictly underneath danmaku, gesture capture, and HUD layers.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { controller?.videoHost = self }
        updateLayerGeometry()
        attachControllerIfReady()
        syncDisplayEDR()
        updateEDRPollTimer()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateLayerGeometry()
        syncDisplayEDR()
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        updateLayerGeometry()
    }

    override func layout() {
        super.layout()
        updateLayerGeometry()
        attachControllerIfReady()
    }

    private func installScreenObservers() {
        let nc = NotificationCenter.default
        let names: [Notification.Name] = [
            NSApplication.didChangeScreenParametersNotification,
            NSWindow.didChangeScreenNotification,
            NSWindow.didChangeScreenProfileNotification
        ]
        for name in names {
            let token = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.syncDisplayEDR()
            }
            screenObservers.append(token)
        }
    }

    /// Lightweight 1.5s headroom check while attached to a window: macOS brightness keys (F1/F2)
    /// and ambient light sensors adjust `maximumExtendedDynamicRangeColorComponentValue` smoothly
    /// without always firing `didChangeScreenParametersNotification`.
    private func updateEDRPollTimer() {
        edrPollTimer?.invalidate()
        edrPollTimer = nil
        guard window != nil, enableHDRNativeOutput else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.syncDisplayEDR()
        }
        timer.tolerance = 0.4
        edrPollTimer = timer
    }

    private func currentDisplayEDR() -> (current: Double, maxPotential: Double) {
        let screen = window?.screen ?? NSScreen.main
        let cur = Double(screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1.0)
        let pot = Double(screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1.0)
        return (max(1.0, cur), max(1.0, pot))
    }

    private func syncDisplayEDR() {
        guard hasAttachedLayer, let controller else { return }
        let edr = currentDisplayEDR()
        controller.updateDisplayEDR(current: edr.current, maxPotential: edr.maxPotential)
    }

    private func updateLayerGeometry() {
        guard let window, bounds.width > 1, bounds.height > 1 else { return }
        let scale = window.backingScaleFactor
        let pixels = convertToBacking(bounds).size
        let target = CGSize(width: pixels.width.rounded(), height: pixels.height.rounded())
        guard target.width > 1, target.height > 1 else { return }
        let changed = target != lastPixelSize || metalLayer.drawableSize != target
        guard changed || metalLayer.contentsScale != scale else { return }
        lastPixelSize = target
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // AppKit owns the frame of this view's backing layer.
        metalLayer.contentsScale = scale
        if metalLayer.drawableSize != target { metalLayer.drawableSize = target }
        CATransaction.commit()
        if changed && hasAttachedLayer { controller?.requestVideoResize() }
    }

    private func attachControllerIfReady() {
        guard !hasAttachedLayer,
              window != nil,
              bounds.width > 1,
              bounds.height > 1,
              let controller else {
            return
        }
        hasAttachedLayer = true
        let edr = currentDisplayEDR()
        controller.attachMetalLayer(
            metalLayer,
            hostView: self,
            enableHDRNativeOutput: enableHDRNativeOutput,
            currentDisplayEDR: edr.current,
            maxPotentialDisplayEDR: edr.maxPotential
        )
    }
}

struct MPVVideoView: NSViewRepresentable {
    let controller: MPVController
    let enableHDRNativeOutput: Bool

    func makeNSView(context: Context) -> MPVMetalHostNSView {
        MPVMetalHostNSView(
            controller: controller,
            enableHDRNativeOutput: enableHDRNativeOutput
        )
    }

    func updateNSView(_ nsView: MPVMetalHostNSView, context: Context) {
        // Layer geometry, backing scale, and display EDR headroom are tracked natively by MPVMetalHostNSView.
    }
}
