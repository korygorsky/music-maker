import LumoraCore
import Synchronization

/// The two ways the one scene is dressed.
public enum TunnelLook: Sendable {
    /// For making: the parts' names on their lanes, chord names, the bar count, and lanes that can be clicked.
    case studio
    /// For the projector: nothing written, and more glow.
    case stage

    /// Whether anything is written on the scene, and its lanes can be clicked.
    var isWritten: Bool { self == .studio }
    /// How much more it glows.
    var glow: Float { self == .stage ? 0.25 : 0 }
}

/// The tunnel's input: the score to draw the road from and where the song is, the tempo and the loudness (and, for
/// a source with no score, notes as they sound); the view picks them up once per frame.
///
/// Post from any thread, but not from inside an audio render callback: posting takes a short lock that the drawing
/// thread also takes once a frame. The engine's scheduler thread (the one that looks ahead and schedules notes) is
/// the place. Every value is clamped here, so the rest of the package can trust it.
public final class TunnelInput: Sendable {
    private struct State {
        var pending: [TunnelNote] = []
        var bpm: Double = 120
        var energy: @Sendable () -> Float = { 0 }
        var position: @Sendable (Double) -> Double? = { _ in nil }
        var shown: [(score: Score, arrival: Arrival)] = []
        var voice: Double?
        var look = TunnelLook.studio
        var pointed: String?
    }

    /// What one frame takes in.
    struct Frame {
        var notes: [TunnelNote]
        var bpm: Double
        var energy: Float
        /// The song's position at this frame, in steps; nil while it's stopped.
        var position: Double? = nil
        /// Scores to draw the road from, in the order they were shown, each with how it takes over.
        var shown: [(score: Score, arrival: Arrival)] = []
        /// The pitch being sung, as a MIDI note with its fraction; nil when nobody is.
        var voice: Double? = nil
        var look = TunnelLook.studio
        /// The part that's pointed at, if one is: its lane's name stands out.
        var pointed: String? = nil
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

    /// Draws the road from this score: the same one the engine plays, so what is seen is what is heard.
    /// - Parameter arrival: how it takes over from the one before, as the engine says it: at once, waiting for a
    ///   bar line, or landed on one. Pass every one the engine reports and the road follows it through jumps,
    ///   takes and one change overtaking another.
    public func show(_ score: Score, _ arrival: Arrival = .now) {
        state.withLock { $0.shown.append((score, arrival)) }
    }

    /// The pitch being sung right now, as a MIDI note with its fraction (60.3 is a little sharp of middle C), or
    /// nil when the singing stops. It draws a trail at the line while it lasts.
    public func sing(_ pitch: Double?) {
        state.withLock { $0.voice = pitch.flatMap { $0.isFinite ? $0 : nil } }
    }

    /// How the scene is dressed from the next frame on.
    public func setLook(_ look: TunnelLook) { state.withLock { $0.look = look } }

    /// The part that's pointed at, by its track's id; nil when none is. Its name stands out over its lane.
    public func point(at part: String?) { state.withLock { $0.pointed = part } }

    /// Asks `source` where the song is, in steps and parts of a step, at the moment a frame is seen (host-clock
    /// seconds), once for every frame drawn, on the thread that draws. Nil while the song is stopped. The road
    /// is tied to this: it should be the position as heard, after the output's delay.
    public func followPosition(_ source: @escaping @Sendable (_ frameTime: Double) -> Double?) {
        state.withLock { $0.position = source }
    }

    /// Everything due by `frameTime` (host seconds), minus notes too late to draw.
    func take(dueBy frameTime: Double) -> Frame {
        let (notes, bpm, energy, position, shown, voice, look, pointed) = state.withLock { state in
            defer { state.shown.removeAll() }
            return (NoteRelease.takeDue(from: &state.pending, by: frameTime), state.bpm, state.energy, state.position, state.shown, state.voice, state.look, state.pointed)
        }
        return Frame(notes: notes, bpm: bpm, energy: min(max(energy(), 0), 1), position: position(frameTime), shown: shown, voice: voice, look: look, pointed: pointed)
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
