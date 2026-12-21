// One track's sound on the render thread: its instrument, played at the exact frame of each event, then
// its insert effects, volume, mute and the ducking gain. It is the render block of the track's
// AVAudioSourceNode; sends to the reverb and delay are that node's mixer connections.
import AVFoundation
import os
import Synchronization

/// One event for the render thread, plain data so it can cross a lock-free queue.
struct TrackCommand: BitwiseCopyable {
    enum Kind: UInt8 { case note, hit }
    var time: Int64          // sample time it starts at
    var kind: Kind
    var midi: Int16
    var hit: UInt8           // DrumHit index
    var velocity: Float
    var durationFrames: Int32
    var index: Int32
}

/// The ducking plan every track follows: dip to `level` (or back to 1) from sample time `at`, over `ramp`.
struct DuckPlan: Sendable {
    var on = false
    var at: Int64 = 0
}

/// What the main side hands the render thread, picked up with a try-lock once per block.
struct TrackInbox {
    var fx = Fx.dry
    var gain = 1.0           // volume^1.6, 0 when muted or removed
    var instrument: (dsp: InstrumentDSP, generation: Int)?
}

final class TrackRenderer: @unchecked Sendable {
    static let maxFrames = 4096
    static let duckedGain = 0.32 // about -10 dB, as engine.ts
    static let ringOut = 2.5     // seconds an old instrument rings after a swap

    let queue = EventQueue<TrackCommand>(capacity: 2048)
    let inbox: OSAllocatedUnfairLock<TrackInbox>
    let duck: OSAllocatedUnfairLock<DuckPlan>
    /// The newest instrument generation the render thread has let go of: the main side may free it.
    let released = Atomic<Int>(0)
    /// The last sample time rendered up to, for the scheduler's clock.
    let renderedTo = Atomic<Int64>(0)

    private let sr: Double
    private var current: InstrumentDSP?
    private var currentGeneration = 0
    private var old: InstrumentDSP?
    private var oldGeneration = 0
    private var oldFramesLeft = 0
    private var inserts: InsertChain
    private var gain = Smoothed(0)
    private var duckGain = 1.0
    private var duckPlan = DuckPlan()
    private var duckStep: Double
    private var pending: UnsafeMutablePointer<TrackCommand>
    private var pendingCount = 0
    private static let pendingCapacity = 1024
    private let left: UnsafeMutablePointer<Float>
    private let right: UnsafeMutablePointer<Float>

    init(sampleRate: Double, duck: OSAllocatedUnfairLock<DuckPlan>) {
        sr = sampleRate
        self.duck = duck
        inbox = OSAllocatedUnfairLock(uncheckedState: TrackInbox())
        inserts = InsertChain(sampleRate: sampleRate)
        gain.setTime(0.1 / 3, sampleRate: sampleRate) // engine.ts ramps volume over 0.1 s
        duckStep = (1 - Self.duckedGain) / (0.15 * sampleRate) // a 0.15 s ramp
        pending = .allocate(capacity: Self.pendingCapacity)
        left = .allocate(capacity: Self.maxFrames)
        right = .allocate(capacity: Self.maxFrames)
    }

    deinit {
        inserts.free()
        pending.deallocate()
        left.deallocate()
        right.deallocate()
    }

    /// The source node's render block.
    func render(_ timestamp: UnsafePointer<AudioTimeStamp>, frames: AVAudioFrameCount,
                _ output: UnsafeMutablePointer<AudioBufferList>) -> OSStatus {
        let n = min(Int(frames), Self.maxFrames)
        let start = Int64(timestamp.pointee.mSampleTime)
        pickUp()
        drain()

        left.update(repeating: 0, count: n)
        right.update(repeating: 0, count: n)
        var cursor = 0
        while pendingCount > 0 && pending[0].time < start + Int64(n) {
            let offset = max(0, Int(pending[0].time - start))
            if offset > cursor {
                renderInstruments(from: cursor, to: offset)
                cursor = offset
            }
            play(pending[0])
            removeFirst()
        }
        if cursor < n { renderInstruments(from: cursor, to: n) }

        inserts.process(left: left, right: right, frames: n)

        for f in 0..<n {
            let g = Float(gain.next() * nextDuck(at: start + Int64(f)))
            left[f] *= g
            right[f] *= g
        }

        let buffers = UnsafeMutableAudioBufferListPointer(output)
        for (c, buffer) in buffers.enumerated() {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            data.update(from: c == 0 ? left : right, count: n)
            if Int(frames) > n { (data + n).update(repeating: 0, count: Int(frames) - n) }
        }
        renderedTo.store(start + Int64(frames), ordering: .releasing)
        return noErr
    }

    private func pickUp() {
        let taken = inbox.withLockIfAvailableUnchecked { box -> (Fx, Double, (InstrumentDSP, Int)?) in
            let swap = box.instrument
            box.instrument = nil
            return (box.fx, box.gain, swap)
        }
        guard let (fx, target, swap) = taken else { return }
        inserts.set(fx)
        gain.target = target
        if let (dsp, generation) = swap, generation != currentGeneration {
            if old != nil { released.store(oldGeneration, ordering: .releasing) }
            old = current
            oldGeneration = currentGeneration
            oldFramesLeft = Int(Self.ringOut * sr)
            current = dsp
            currentGeneration = generation
        }
        if let plan = duck.withLockIfAvailable({ $0 }) { duckPlan = plan }
    }

    /// Moves queued events into `pending`, kept in time order (humanize can put a later step's note first).
    private func drain() {
        while pendingCount < Self.pendingCapacity, let command = queue.pop() {
            var i = pendingCount
            while i > 0 && pending[i - 1].time > command.time {
                pending[i] = pending[i - 1]
                i -= 1
            }
            pending[i] = command
            pendingCount += 1
        }
    }

    private func removeFirst() {
        pendingCount -= 1
        if pendingCount > 0 { memmove(pending, pending + 1, pendingCount * MemoryLayout<TrackCommand>.stride) }
    }

    private func play(_ c: TrackCommand) {
        guard let current else { return }
        switch c.kind {
        case .note:
            current.note(midi: Int(c.midi), velocity: c.velocity, durationFrames: Int(c.durationFrames), index: Int(c.index))
        case .hit:
            current.hit(DrumHit.allCases[Int(c.hit)], velocity: c.velocity)
        }
    }

    private func renderInstruments(from a: Int, to b: Int) {
        let count = b - a
        current?.render(left: left + a, right: right + a, frames: count)
        if let old {
            old.render(left: left + a, right: right + a, frames: count)
            oldFramesLeft -= count
            if oldFramesLeft <= 0 {
                self.old = nil
                released.store(oldGeneration, ordering: .releasing)
            }
        }
    }

    @inline(__always) private func nextDuck(at time: Int64) -> Double {
        let target = duckPlan.on && time >= duckPlan.at ? Self.duckedGain : (!duckPlan.on && time >= duckPlan.at ? 1 : duckGain)
        if duckGain < target { duckGain = min(target, duckGain + duckStep) }
        else if duckGain > target { duckGain = max(target, duckGain - duckStep) }
        return duckGain
    }
}
