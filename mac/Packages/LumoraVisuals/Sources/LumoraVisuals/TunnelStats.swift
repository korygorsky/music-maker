import CoreGraphics
import Foundation

/// How the last second of frames went.
public struct TunnelStats: Sendable, CustomStringConvertible {
    public var framesPerSecond: Double
    /// Main-thread time per frame spent stepping and encoding, in milliseconds (average).
    public var cpuMilliseconds: Double
    /// Main-thread time per frame spent waiting for a drawable, in milliseconds (average).
    public var drawableWaitMilliseconds: Double
    /// GPU time per frame, in milliseconds (average).
    public var gpuMilliseconds: Double
    /// Frames skipped because the GPU still held every frame slot (the main thread never waits for it).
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

/// Tallies display-link callbacks, drawn or skipped, into a `TunnelStats` about once a second.
struct StatsWindow {
    private var start: Double?
    private var frames = 0
    private var cpu: Double = 0
    private var drawableWait: Double = 0
    private var skipped = 0

    mutating func recordFrame(cpu seconds: Double, drawableWait wait: Double, at now: Double) {
        begin(at: now)
        frames += 1
        cpu += seconds
        drawableWait += wait
    }

    mutating func recordSkip(at now: Double) {
        begin(at: now)
        skipped += 1
    }

    /// The window's stats if a second has passed (and starts a new window), else nil.
    mutating func report(at now: Double, gpuSeconds: () -> Double, drawableSize: CGSize) -> TunnelStats? {
        guard let start, now - start >= 1 else { return nil }
        let span = now - start
        let stats = TunnelStats(
            framesPerSecond: Double(frames) / span,
            cpuMilliseconds: frames > 0 ? cpu / Double(frames) * 1000 : 0,
            drawableWaitMilliseconds: frames > 0 ? drawableWait / Double(frames) * 1000 : 0,
            gpuMilliseconds: gpuSeconds() * 1000,
            skippedFrames: skipped,
            drawableSize: drawableSize
        )
        self = StatsWindow()
        self.start = now
        return stats
    }

    private mutating func begin(at now: Double) {
        if start == nil { start = now }
    }
}
