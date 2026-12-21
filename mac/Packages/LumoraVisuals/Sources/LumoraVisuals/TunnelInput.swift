import Synchronization

/// The tunnel's input: post notes, tempo and loudness from any thread (the audio engine's, typically); the view
/// picks them up once per frame. Posting never waits on drawing.
public final class TunnelInput: Sendable {
    private struct State {
        var pending: [PlayedNote] = []
        var bpm: Double = 120
        var energy: Float = 0
    }

    /// What one frame takes in.
    struct Frame {
        var notes: [PlayedNote]
        var bpm: Double
        var energy: Float
    }

    private let state = Mutex(State())

    public init() {}

    /// A note or hit, at the host time it sounds. Post it early if you like (the audio engine schedules about
    /// 100 ms ahead); the tunnel holds it until its frame.
    public func play(_ note: PlayedNote) {
        state.withLock { state in
            if state.pending.count >= NoteRelease.capacity { state.pending.removeFirst() }
            state.pending.append(note)
        }
    }

    public func setTempo(_ bpm: Double) {
        state.withLock { $0.bpm = bpm }
    }

    /// 0–1: how loud the music is right now (the web app averaged the master FFT). The tunnel eases toward it.
    public func setEnergy(_ energy: Float) {
        state.withLock { $0.energy = min(max(energy, 0), 1) }
    }

    /// Everything due by `frameTime` (host seconds), minus notes too late to draw.
    func take(dueBy frameTime: Double) -> Frame {
        state.withLock { state in
            Frame(
                notes: NoteRelease.takeDue(from: &state.pending, by: frameTime),
                bpm: state.bpm,
                energy: state.energy
            )
        }
    }
}

extension TunnelSimulation {
    /// Takes in one frame's input: tempo and loudness first (new blocks move at the new tempo), then the notes.
    mutating func take(_ frame: TunnelInput.Frame) {
        setTempo(frame.bpm)
        energyTarget = frame.energy
        for note in frame.notes { apply(note) }
    }
}
