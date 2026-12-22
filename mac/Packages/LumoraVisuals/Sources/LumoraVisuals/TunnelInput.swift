import Synchronization

/// The tunnel's input: post notes, tempo and loudness; the view picks them up once per frame.
///
/// Post from any thread, but not from inside an audio render callback: posting takes a short lock that the drawing
/// thread also takes once a frame. The engine's scheduler thread (the one that looks ahead and schedules notes) is
/// the place. Every value is clamped here, so the rest of the package can trust it.
public final class TunnelInput: Sendable {
    private struct State {
        var pending: [TunnelNote] = []
        var bpm: Double = 120
        var energy: @Sendable () -> Float = { 0 }
    }

    /// What one frame takes in.
    struct Frame {
        var notes: [TunnelNote]
        var bpm: Double
        var energy: Float
    }

    private let state = Mutex(State())

    public init() {}

    /// A note or hit, at the host time it sounds. Post it early if you like (the audio engine schedules about
    /// 100 ms ahead); the tunnel holds it until its frame.
    public func play(_ note: TunnelNote) {
        var note = note
        note.velocity = min(max(note.velocity, 0), 1)
        note.duration = max(note.duration, 0)
        state.withLock { state in
            if state.pending.count >= NoteRelease.capacity { state.pending.removeFirst() }
            state.pending.append(note)
        }
    }

    /// Beats per minute, kept within 20–400.
    public func setTempo(_ bpm: Double) {
        let bpm = min(max(bpm, 20), 400)
        state.withLock { $0.bpm = bpm }
    }

    /// 0–1: how loud the music is right now (the web app averaged the master FFT). The tunnel eases toward it.
    public func setEnergy(_ energy: Float) { followEnergy { energy } }

    /// Asks `source` how loud the music is, 0–1, once for every frame drawn, on the thread that draws.
    public func followEnergy(_ source: @escaping @Sendable () -> Float) {
        state.withLock { $0.energy = source }
    }

    /// Everything due by `frameTime` (host seconds), minus notes too late to draw.
    func take(dueBy frameTime: Double) -> Frame {
        let (notes, bpm, energy) = state.withLock { state in
            (NoteRelease.takeDue(from: &state.pending, by: frameTime), state.bpm, state.energy)
        }
        return Frame(notes: notes, bpm: bpm, energy: min(max(energy(), 0), 1))
    }
}

/// How held notes are released to frames.
enum NoteRelease {
    /// A note this late is dropped instead of drawn: after a pause, a minute of queued notes would otherwise all
    /// launch at once.
    static let staleAfter: Double = 0.25
    /// The most notes held between frames (a few seconds of a busy song); the oldest go first.
    static let capacity = 1024

    /// Removes from `pending` every note due by `frameTime` and returns the ones still fresh, in time order.
    static func takeDue(from pending: inout [TunnelNote], by frameTime: Double) -> [TunnelNote] {
        var due: [TunnelNote] = []
        pending.removeAll { note in
            guard note.time <= frameTime else { return false }
            if note.time >= frameTime - staleAfter { due.append(note) }
            return true
        }
        due.sort { $0.time < $1.time }
        return due
    }
}
