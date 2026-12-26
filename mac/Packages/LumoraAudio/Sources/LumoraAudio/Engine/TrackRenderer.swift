// One track's sound on the render thread: its instrument, played at the exact frame of each event, then
// its insert effects, volume, mute and the ducking gain. It is the render block of the track's
// AVAudioSourceNode; sends to the reverb and delay are that node's mixer connections.
import LumoraCore
import AVFoundation
import os
import Synchronization

/// One event for the render thread, plain data so it can cross a lock-free queue. `time` is a sample time.
enum TrackCommand: BitwiseCopyable {
    case note(time: Int64, midi: Int16, velocity: Float, durationFrames: Int32, index: Int32)
    case hit(time: Int64, DrumHit, velocity: Float)

    var time: Int64 {
        switch self {
        case .note(let time, _, _, _, _), .hit(let time, _, _): time
        }
    }
}

/// The ducking plan every track follows: dip to `duckedGain` when `on` (or back to 1 when not) from
/// sample time `at`, over 0.15 s. With no time it's from now on, whatever the clock says: on another output
/// device the clock can start over, behind any time taken from it before.
struct DuckPlan: Equatable, Sendable {
    var on = false
    var at: Int64?
}

/// The ducking gain, sample by sample, following the plan.
struct Ducker {
    static let duckedGain = 0.32 // about -10 dB, as engine.ts

    var plan = DuckPlan()
    private var gain = 1.0
    private let step: Double

    init(sampleRate: Double) {
        step = (1 - Self.duckedGain) / (0.15 * sampleRate) // a 0.15 s ramp
    }

    @inline(__always) mutating func next(at time: Int64) -> Double {
        let target = plan.at.map { time < $0 } == true ? gain : (plan.on ? Self.duckedGain : 1)
        if gain < target { gain = min(target, gain + step) }
        else if gain > target { gain = max(target, gain - step) }
        return gain
    }
}

/// What the main side hands the render thread, picked up with a try-lock once per block.
struct TrackInbox {
    var fx = Fx()
    var gain = 1.0           // volume^1.6 with the instrument's level and the mix's trim, 0 when muted or removed
    var pan = 0.0            // -1 left to 1 right
    var instrument: (dsp: InstrumentDSP, generation: Int)?
}

final class TrackRenderer: @unchecked Sendable {
    static let maxFrames = 4096
    static let ringOut = 2.5     // seconds an old instrument rings after a swap

    let queue = EventQueue<TrackCommand>(capacity: 2048)
    let inbox: OSAllocatedUnfairLock<TrackInbox>
    let duck: OSAllocatedUnfairLock<DuckPlan>
    /// The newest instrument generation the render thread has let go of: the main side may free it.
    let released = Atomic<Int>(0)

    private let sr: Double
    private var current: InstrumentDSP?
    private var currentGeneration = 0
    private var old: InstrumentDSP?
    private var oldGeneration = 0
    private var oldFramesLeft = 0
    private var inserts: InsertChain
    private var gain = Smoothed(0)
    private var balance = (left: Smoothed(1), right: Smoothed(1))
    private var ducker: Ducker
    private var pending: UnsafeMutablePointer<TrackCommand>
    private var pendingCount = 0
    private var lastStart: Int64 = 0
    private static let pendingCapacity = 1024
    private let left: UnsafeMutablePointer<Float>
    private let right: UnsafeMutablePointer<Float>

    init(sampleRate: Double, duck: OSAllocatedUnfairLock<DuckPlan>) {
        sr = sampleRate
        self.duck = duck
        inbox = OSAllocatedUnfairLock(uncheckedState: TrackInbox())
        inserts = InsertChain(sampleRate: sampleRate)
        gain.setTime(0.1 / 3, sampleRate: sampleRate) // engine.ts ramps volume over 0.1 s
        balance.left.setTime(0.1 / 3, sampleRate: sampleRate)
        balance.right.setTime(0.1 / 3, sampleRate: sampleRate)
        ducker = Ducker(sampleRate: sampleRate)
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

    /// The source node's render block. Renders in chunks of up to `maxFrames`.
    func render(_ timestamp: UnsafePointer<AudioTimeStamp>, frames: AVAudioFrameCount,
                _ output: UnsafeMutablePointer<AudioBufferList>) -> OSStatus {
        let start = Int64(timestamp.pointee.mSampleTime)
        // The clock went backwards (the engine restarted): what's pending belongs to the old timeline.
        if start < lastStart { pendingCount = 0 }
        lastStart = start
        pickUp()
        drain()
        let buffers = UnsafeMutableAudioBufferListPointer(output)
        var done = 0
        while done < Int(frames) {
            let n = min(Int(frames) - done, Self.maxFrames)
            renderChunk(start: start + Int64(done), frames: n)
            for (c, buffer) in buffers.enumerated() {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                (data + done).update(from: c == 0 ? left : right, count: n)
            }
            done += n
        }
        return noErr
    }

    private func renderChunk(start: Int64, frames n: Int) {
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
            let g = gain.next() * ducker.next(at: start + Int64(f))
            left[f] *= Float(g * balance.left.next())
            right[f] *= Float(g * balance.right.next())
        }
    }

    private func pickUp() {
        let taken = inbox.withLockIfAvailableUnchecked { box -> (Fx, Double, Double, (InstrumentDSP, Int)?) in
            let swap = box.instrument
            box.instrument = nil
            return (box.fx, box.gain, box.pan, swap)
        }
        guard let (fx, target, pan, swap) = taken else { return }
        inserts.set(fx)
        gain.target = target
        // A balance, not a pan law: the far side is turned down and the near side left alone, so a part in the
        // middle is untouched and nothing gets louder.
        balance.left.target = min(1, max(0, 1 - pan))
        balance.right.target = min(1, max(0, 1 + pan))
        if let (dsp, generation) = swap, generation != currentGeneration {
            // Let go of the instrument still ringing out before saying so, so the main side frees it, not us.
            let dropped = old != nil ? oldGeneration : nil
            old = current
            if let dropped { released.store(dropped, ordering: .releasing) }
            oldGeneration = currentGeneration
            oldFramesLeft = Int(Self.ringOut * sr)
            current = dsp
            currentGeneration = generation
        }
        if let plan = duck.withLockIfAvailable({ $0 }) { ducker.plan = plan }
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
        switch c {
        case .note(_, let midi, let velocity, let frames, let index):
            current.note(midi: Int(midi), velocity: velocity, durationFrames: Int(frames), index: Int(index))
        case .hit(_, let hit, let velocity):
            current.hit(hit, velocity: velocity)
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
}
