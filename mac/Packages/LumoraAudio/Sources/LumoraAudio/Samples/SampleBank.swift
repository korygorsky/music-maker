// Decoded samples and the key/velocity map over them: what the native sampler plays.
@preconcurrency import AVFoundation

/// One decoded recording, kept as interleaved half floats: the grand piano alone is ~180 stereo seconds.
final class SampleData: @unchecked Sendable {
    let frames: Int
    let channels: Int
    let sampleRate: Double
    /// Written once in init, read-only after: safe to read from the render thread.
    let storage: UnsafeMutableBufferPointer<Float16>

    /// The longest a sample is kept, with a short fade at the cut. Long piano tails are the only ones cut.
    static let maxSeconds = 6.0

    init(file url: URL) throws {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch { throw SampleError.unreadable(url) }
        let format = file.processingFormat
        let rate = format.sampleRate
        let total = min(Int(file.length), Int(Self.maxSeconds * rate))
        guard total > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(total)) else {
            throw SampleError.unreadable(url)
        }
        do { try file.read(into: buffer, frameCount: AVAudioFrameCount(total)) } catch { throw SampleError.unreadable(url) }
        guard let channelData = buffer.floatChannelData else { throw SampleError.unreadable(url) }
        let n = Int(buffer.frameLength)
        let ch = min(2, Int(format.channelCount))
        frames = n
        channels = ch
        sampleRate = rate
        storage = .allocate(capacity: max(1, n * ch))
        let fadeStart = Int(file.length) > n ? n - Int(0.05 * rate) : n
        for c in 0..<ch {
            let src = channelData[c]
            for i in 0..<n {
                var v = src[i]
                if i >= fadeStart { v *= Float(n - i) / Float(n - fadeStart) }
                storage[i * ch + c] = Float16(v)
            }
        }
    }

    /// A sample made in code (tests).
    init(mono: [Float], sampleRate: Double) {
        frames = mono.count
        channels = 1
        self.sampleRate = sampleRate
        storage = .allocate(capacity: max(1, mono.count))
        for (i, v) in mono.enumerated() { storage[i] = Float16(v) }
    }

    deinit { storage.deallocate() }

    /// Linear-interpolated frame at a fractional position; zero past the end.
    @inline(__always) func frame(at position: Double) -> (Float, Float) {
        let i = Int(position)
        guard i >= 0, i + 1 < frames else { return (0, 0) }
        let t = Float(position - Double(i))
        if channels == 1 {
            let a = Float(storage[i]), b = Float(storage[i + 1])
            let v = a + (b - a) * t
            return (v, v)
        }
        let al = Float(storage[2 * i]), bl = Float(storage[2 * i + 2])
        let ar = Float(storage[2 * i + 1]), br = Float(storage[2 * i + 3])
        return (al + (bl - al) * t, ar + (br - ar) * t)
    }
}

/// Which sample plays for a key and velocity, and how (smplr's preset regions).
struct SampleRegion: Sendable {
    var sample: Int
    var keys: ClosedRange<Int>
    var velocities: ClosedRange<Int> = 1...127
    /// The key the recording sounds at.
    var pitch: Double
    var tuneCents: Double = 0
    var volumeDb: Double = 0
    /// Loop points in frames of the recording, for sounds held past their end.
    var loop: (start: Double, end: Double)?
    /// smplr's per-layer low-pass (the grand piano's softest layer).
    var lowpass: Double?
    /// Linear fade after release, smplr's `ampRelease`.
    var release: Double = 0.3
    /// Whether velocity sets the level (smplr's `ampVelTrack`); off where velocity layers do the work.
    var velocityTracks = true
}

/// A loaded sample instrument: regions over decoded recordings, and named groups for drum machines.
final class SampleBank: Sendable {
    let samples: [SampleData]
    let regions: [SampleRegion]
    /// Drum machines: a group name ("Kick", "Hi-Hat Open") to the region it plays.
    let groups: [String: Int]

    init(samples: [SampleData], regions: [SampleRegion], groups: [String: Int] = [:]) {
        self.samples = samples
        self.regions = regions
        self.groups = groups
    }

    /// The region for a key and MIDI velocity, if any.
    /// Falls back to the nearest recording in the velocity layer when no region covers the key (a sample that
    /// didn't decode leaves a gap).
    func region(key: Int, velocity: Int) -> Int? {
        if let exact = regions.firstIndex(where: { $0.keys.contains(key) && $0.velocities.contains(velocity) }) { return exact }
        var best: Int?
        var distance = Double.infinity
        for (i, r) in regions.enumerated() where r.velocities.contains(velocity) {
            let d = abs(r.pitch - Double(key))
            if d < distance { distance = d; best = i }
        }
        return best ?? regions.firstIndex { $0.keys.contains(key) }
    }
}

/// smplr's `spreadKeyRanges`: each sample covers the keys nearer to it than to its neighbours.
func spreadKeyRanges(_ roots: [Int]) -> [(root: Int, keys: ClosedRange<Int>)] {
    let sorted = Array(Set(roots)).sorted()
    return sorted.indices.map { i in
        let low = i == 0 ? 0 : (sorted[i - 1] + sorted[i]) / 2 + 1
        let high = i == sorted.count - 1 ? 127 : (sorted[i] + sorted[i + 1]) / 2
        return (sorted[i], low...high)
    }
}
