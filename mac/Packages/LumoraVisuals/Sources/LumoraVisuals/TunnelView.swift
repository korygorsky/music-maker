import AppKit
import MetalKit
import OSLog
import QuartzCore
import SwiftUI

/// The tunnel, for SwiftUI. Feed it through `input`.
///
/// ```swift
/// let input = TunnelInput()
/// TunnelView(input: input).ignoresSafeArea()
/// input.show(Score(song: song)) // the road is drawn from the score the engine plays
/// input.followPosition { engine.heardPosition(atHost: $0) }
/// ```
public struct TunnelView: NSViewRepresentable {
    public let input: TunnelInput
    /// Called about once a second with frame-rate and timing numbers; for a debug overlay or the console.
    public var onStats: (@MainActor (TunnelStats) -> Void)?
    /// Called when the picture is clicked, with the part whose lane was under the click (studio look), or nil.
    public var onClick: (@MainActor (_ part: String?) -> Void)?

    public init(
        input: TunnelInput, onStats: (@MainActor (TunnelStats) -> Void)? = nil, onClick: (@MainActor (_ part: String?) -> Void)? = nil
    ) {
        self.input = input
        self.onStats = onStats
        self.onClick = onClick
    }

    public func makeNSView(context: Context) -> TunnelMTKView {
        let view = TunnelMTKView(input: input)
        view.onStats = onStats
        view.onClick = onClick
        return view
    }

    public func updateNSView(_ view: TunnelMTKView, context: Context) {
        view.onStats = onStats
        view.onClick = onClick
    }
}

/// The AppKit view behind `TunnelView`: an `MTKView` driven by its own display link on the main thread.
///
/// It never blocks the main thread on the GPU: if every frame slot is still in flight it skips the frame rather
/// than wait. It stops drawing entirely while its window is minimized, hidden or fully covered.
public final class TunnelMTKView: MTKView {
    private static let log = Logger(subsystem: "Lumora", category: "Visuals")

    var onStats: (@MainActor (TunnelStats) -> Void)?
    var onClick: (@MainActor (String?) -> Void)?
    /// Where the mouse went down, until it comes up.
    private var pressedAt: CGPoint?

    private let input: TunnelInput
    /// Nil only if Metal couldn't start (logged); the view then stays empty.
    private let renderer: TunnelRenderer?
    private var simulation = TunnelSimulation(seed: UInt64(Date().timeIntervalSince1970))
    private var clock = FrameClock()
    private var windowObservers: [NSObjectProtocol] = []
    private var statsWindow = StatsWindow()

    init(input: TunnelInput) {
        self.input = input
        do {
            renderer = try TunnelRenderer()
        } catch {
            Self.log.error("The tunnel can't draw: Metal didn't start (\(String(describing: error), privacy: .public)).")
            renderer = nil
        }
        super.init(frame: .zero, device: renderer?.device)
        colorPixelFormat = TunnelRenderer.outputFormat
        depthStencilPixelFormat = .invalid
        sampleCount = 1
        framebufferOnly = true
        autoResizeDrawable = true
        enableSetNeedsDisplay = false
        isPaused = true // until it's in a visible window
        if let layer = layer as? CAMetalLayer {
            // three.js wrote sRGB for the browser to show; ask for the same color space.
            layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            layer.maximumDrawableCount = 3
        }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("TunnelMTKView is made in code")
    }

    isolated deinit {
        windowObservers.forEach(NotificationCenter.default.removeObserver)
    }

    /// A point of a view `size` big, from its bottom left, as the picture has it: -1 to 1 each way, y up.
    static func picturePoint(_ at: CGPoint, in size: CGSize) -> SIMD2<Float> {
        SIMD2(Float(at.x / size.width) * 2 - 1, Float(at.y / size.height) * 2 - 1)
    }

    /// How far the mouse may move between going down and coming up and still be a click, in points.
    static let clickSlop: CGFloat = 4

    public override func mouseDown(with event: NSEvent) {
        guard onClick != nil else { return super.mouseDown(with: event) }
        pressedAt = convert(event.locationInWindow, from: nil)
    }

    /// A click is the mouse coming up where it went down: pressing and dragging away is not one.
    public override func mouseUp(with event: NSEvent) {
        guard let onClick, let pressedAt, bounds.width > 0, bounds.height > 0 else { return super.mouseUp(with: event) }
        self.pressedAt = nil
        let at = convert(event.locationInWindow, from: nil)
        guard hypot(at.x - pressedAt.x, at.y - pressedAt.y) <= Self.clickSlop else { return }
        onClick(simulation.lane(at: Self.picturePoint(at, in: bounds.size), aspect: Float(bounds.width / bounds.height)))
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        guard let window else {
            setRunning(false)
            return
        }
        observe(NSWindow.didChangeOcclusionStateNotification, of: window) { $0.updateRunning() }
        observe(NSWindow.didChangeScreenNotification, of: window) { $0.matchScreenRefreshRate() }
        matchScreenRefreshRate()
        updateRunning()
    }

    private func observe(
        _ name: Notification.Name, of window: NSWindow, _ action: @escaping @MainActor @Sendable (TunnelMTKView) -> Void
    ) {
        windowObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated {
                if let self { action(self) }
            }
        })
    }

    private func matchScreenRefreshRate() {
        preferredFramesPerSecond = window?.screen?.maximumFramesPerSecond ?? 60
    }

    private func updateRunning() {
        setRunning(window?.occlusionState.contains(.visible) ?? false)
    }

    private func setRunning(_ running: Bool) {
        guard running == isPaused else { return }
        if running {
            // Neither the animation nor the stats count the time away.
            clock.restart()
            statsWindow = StatsWindow()
        }
        isPaused = !running
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let renderer else { return }
        let started = CACurrentMediaTime()
        defer { reportStatsIfDue(at: started, renderer: renderer) }
        // Never wait for the GPU here: if all frame slots are busy, skip this frame.
        guard renderer.hasFreeSlot else {
            statsWindow.recordSkip(at: started)
            return
        }

        // Notes due by the time this frame reaches the screen, about one refresh from now.
        let frameInterval = 1 / Double(max(preferredFramesPerSecond, 30))
        simulation.advance(taking: input.take(dueBy: started + frameInterval), dt: clock.advance(to: started))

        let beforeDrawable = CACurrentMediaTime()
        let drawable = currentDrawable
        let drawableWait = CACurrentMediaTime() - beforeDrawable
        guard let drawable, let commandBuffer = renderer.queue.makeCommandBuffer() else { return }
        commandBuffer.label = "Tunnel frame"
        do {
            // hasFreeSlot held, and only this view takes slots, so this encodes.
            guard try renderer.encodeFrame(simulation, output: drawable.texture, into: commandBuffer) else { return }
        } catch {
            Self.log.error("A tunnel frame failed to encode: \(String(describing: error), privacy: .public)")
            return
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
        statsWindow.recordFrame(
            cpu: CACurrentMediaTime() - started - drawableWait, drawableWait: drawableWait, at: started
        )
    }

    private func reportStatsIfDue(at now: Double, renderer: TunnelRenderer) {
        guard let onStats else { return }
        if let stats = statsWindow.report(at: now, gpuSeconds: renderer.takeAverageGPUSeconds, drawableSize: drawableSize) {
            onStats(stats)
        }
    }
}
