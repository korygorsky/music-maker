import AppKit
import MetalKit
import QuartzCore
import Synchronization
import SwiftUI

/// The tunnel, for SwiftUI. Feed it through `input`.
///
/// ```swift
/// let input = TunnelInput()
/// TunnelView(input: input).ignoresSafeArea()
/// // from the audio engine, on any thread:
/// input.play(PlayedNote(role: .bass, sound: .pitched([45]), velocity: 0.8, duration: 0.2, time: hostTime))
/// ```
public struct TunnelView: NSViewRepresentable {
    public let input: TunnelInput
    /// Called about once a second with frame-rate and timing numbers; for a debug overlay or the console.
    public var onStats: (@MainActor (TunnelStats) -> Void)?

    public init(input: TunnelInput, onStats: (@MainActor (TunnelStats) -> Void)? = nil) {
        self.input = input
        self.onStats = onStats
    }

    public func makeNSView(context: Context) -> TunnelMTKView {
        let view = TunnelMTKView(input: input)
        view.onStats = onStats
        return view
    }

    public func updateNSView(_ view: TunnelMTKView, context: Context) {
        view.onStats = onStats
    }
}

/// How the last second of frames went.
public struct TunnelStats: Sendable, CustomStringConvertible {
    public var framesPerSecond: Double
    /// Main-thread time per frame spent stepping and encoding, in milliseconds (average).
    public var cpuMilliseconds: Double
    /// Main-thread time per frame spent waiting for a drawable, in milliseconds (average).
    public var drawableWaitMilliseconds: Double
    /// GPU time per frame, in milliseconds (average).
    public var gpuMilliseconds: Double
    /// Frames skipped because the GPU still held every buffer (the main thread never waits for it).
    public var skippedFrames: Int
    public var drawableSize: CGSize

    public var description: String {
        String(
            format: "%.1f fps, cpu %.2f ms, drawable wait %.2f ms, gpu %.2f ms, skipped %d, %d×%d",
            framesPerSecond, cpuMilliseconds, drawableWaitMilliseconds, gpuMilliseconds, skippedFrames,
            Int(drawableSize.width), Int(drawableSize.height)
        )
    }
}

/// The AppKit view behind `TunnelView`: an `MTKView` driven by its own display link on the main thread.
///
/// It never blocks the main thread on the GPU: if every frame slot is still in flight it skips the frame rather
/// than wait. It stops drawing entirely while its window is minimized, hidden or fully covered.
public final class TunnelMTKView: MTKView {
    var onStats: (@MainActor (TunnelStats) -> Void)?

    private let input: TunnelInput
    private var renderer: TunnelRenderer?
    private var simulation = TunnelSimulation(seed: UInt64(Date().timeIntervalSince1970))
    private var clock = FrameClock()
    private var frameIndex = 0
    private let inFlight = DispatchSemaphore(value: TunnelRenderer.maxFramesInFlight)
    private let gpuTime = GPUTimeTally()
    private var occlusionObserver: NSObjectProtocol?
    private var statsWindow = StatsWindow()

    init(input: TunnelInput) {
        self.input = input
        let renderer = try? TunnelRenderer()
        self.renderer = renderer
        super.init(frame: .zero, device: renderer?.device)
        colorPixelFormat = TunnelRenderer.outputFormat
        depthStencilPixelFormat = .invalid
        sampleCount = 1
        framebufferOnly = true
        autoResizeDrawable = true
        enableSetNeedsDisplay = false
        isPaused = true // until it's in a visible window
        delegate = nil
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
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        guard let window else {
            setRunning(false)
            return
        }
        preferredFramesPerSecond = window.screen?.maximumFramesPerSecond ?? 60
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateRunning() }
        }
        updateRunning()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        preferredFramesPerSecond = window?.screen?.maximumFramesPerSecond ?? 60
    }

    private func updateRunning() {
        setRunning(window?.occlusionState.contains(.visible) ?? false)
    }

    private func setRunning(_ running: Bool) {
        guard running == isPaused else { return }
        if running { clock.restart() }
        isPaused = !running
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let renderer else { return }
        // Never wait for the GPU here: if all slots are busy, skip this frame.
        guard inFlight.wait(timeout: .now()) == .success else {
            statsWindow.skipped += 1
            return
        }
        let started = CACurrentMediaTime()
        let dt = clock.advance(to: started)
        // Notes due by the time this frame reaches the screen, about one refresh from now.
        let frameInterval = 1 / Double(max(preferredFramesPerSecond, 30))
        simulation.take(input.take(dueBy: started + frameInterval))
        simulation.step(dt: dt)

        let beforeDrawable = CACurrentMediaTime()
        let drawable = currentDrawable
        let drawableWait = CACurrentMediaTime() - beforeDrawable
        guard let drawable, let commandBuffer = renderer.queue.makeCommandBuffer() else {
            inFlight.signal()
            return
        }
        commandBuffer.label = "Tunnel frame"
        do {
            try renderer.encode(
                simulation, slot: frameIndex % TunnelRenderer.maxFramesInFlight, output: drawable.texture,
                into: commandBuffer
            )
        } catch {
            inFlight.signal()
            return
        }
        frameIndex += 1
        let semaphore = inFlight
        let gpuTime = gpuTime
        commandBuffer.addCompletedHandler { buffer in
            gpuTime.add(buffer.gpuEndTime - buffer.gpuStartTime)
            semaphore.signal()
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()

        statsWindow.record(cpu: CACurrentMediaTime() - started - drawableWait, drawableWait: drawableWait, at: started)
        if statsWindow.elapsed(at: started) >= 1 { reportStats(at: started) }
    }

    private func reportStats(at now: Double) {
        let stats = statsWindow.stats(at: now, gpuSeconds: gpuTime.takeAverage(), drawableSize: drawableSize)
        statsWindow = StatsWindow(start: now)
        onStats?(stats)
    }

    private struct StatsWindow {
        var start: Double?
        var frames = 0
        var cpu: Double = 0
        var drawableWait: Double = 0
        var skipped = 0

        mutating func record(cpu seconds: Double, drawableWait wait: Double, at now: Double) {
            if start == nil { start = now }
            frames += 1
            cpu += seconds
            drawableWait += wait
        }

        func elapsed(at now: Double) -> Double {
            now - (start ?? now)
        }

        func stats(at now: Double, gpuSeconds: Double, drawableSize: CGSize) -> TunnelStats {
            let span = max(elapsed(at: now), 0.001)
            return TunnelStats(
                framesPerSecond: Double(frames) / span,
                cpuMilliseconds: frames > 0 ? cpu / Double(frames) * 1000 : 0,
                drawableWaitMilliseconds: frames > 0 ? drawableWait / Double(frames) * 1000 : 0,
                gpuMilliseconds: gpuSeconds * 1000,
                skippedFrames: skipped,
                drawableSize: drawableSize
            )
        }
    }
}

/// GPU seconds per frame, added from command buffers' completion handlers (any thread) and read once a second.
private final class GPUTimeTally: Sendable {
    private let tally = Mutex<(total: Double, count: Int)>((0, 0))

    func add(_ seconds: Double) {
        guard seconds > 0 else { return }
        tally.withLock { $0.total += seconds; $0.count += 1 }
    }

    /// The average since the last call, and starts over.
    func takeAverage() -> Double {
        tally.withLock { value in
            defer { value = (0, 0) }
            return value.count > 0 ? value.total / Double(value.count) : 0
        }
    }
}
