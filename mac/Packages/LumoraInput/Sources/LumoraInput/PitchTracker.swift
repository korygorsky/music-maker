// Turns a stream of mic samples into pitch frames. The web app polled an AnalyserNode every 12 ms and read its
// latest 2048 samples; this does the same on a fixed hop of the samples themselves, so the frames don't depend
// on when a timer happens to fire, and the same audio always gives the same frames (from a mic or a file).

public struct PitchTracker: Sendable {
    /// Samples per frame: the web analyser's fftSize.
    public static let window = 2048
    /// Seconds between frames: the web recorder's poll interval.
    public static let hopSeconds = 0.012

    public let sampleRate: Double
    public let hop: Int
    private var buffer: [Float] = []
    /// Samples seen so far, counting the ones already let go.
    private var consumed = 0
    /// The sample position where the next frame ends.
    private var nextEnd = PitchTracker.window
    /// Stream time (seconds) of sample 0.
    private var origin: Double

    /// `origin` is the time, on whatever clock the caller uses, of the first sample it will push.
    public init(sampleRate: Double, origin: Double = 0) {
        self.sampleRate = sampleRate
        self.origin = origin
        hop = Int((sampleRate * PitchTracker.hopSeconds).rounded())
    }

    /// Adds samples and returns a frame for every hop they complete. A frame's time is the time of its last
    /// sample's end: when the web's analyser would have been read.
    public mutating func push(_ samples: [Float]) -> [PitchFrame] {
        buffer.append(contentsOf: samples)
        var frames: [PitchFrame] = []
        let total = consumed + buffer.count
        while nextEnd <= total {
            let from = nextEnd - PitchTracker.window - consumed
            let win = Array(buffer[from..<(from + PitchTracker.window)])
            let level = rms(win)
            frames.append(PitchFrame(time: origin + Double(nextEnd) / sampleRate,
                                     hz: voicedPitch(win, sampleRate: sampleRate, level: level), level: level))
            nextEnd += hop
        }
        // Keep only what the next frame still needs.
        let keepFrom = nextEnd - PitchTracker.window - consumed
        if keepFrom > 0 {
            let drop = min(keepFrom, buffer.count)
            buffer.removeFirst(drop)
            consumed += drop
        }
        return frames
    }
}
