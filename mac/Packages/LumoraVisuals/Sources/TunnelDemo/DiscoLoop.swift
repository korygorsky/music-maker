import Foundation
import LumoraCore
import LumoraVisuals

/// A synthetic 16-bar disco loop, so the tunnel can be watched without the audio engine: kick on every beat,
/// claps on 2 and 4, offbeat hats, chord stabs, octave bass, a sixteenth-note arp, and a lead in the second half.
struct DiscoLoop {
    static let bpm: Double = 122
    static let stepsPerBar = 16
    static let bars = 16
    static var stepSeconds: Double { 60 / bpm / 4 }

    private struct Chord {
        let voicing: [Int]
        let root: Int
    }

    // Am7 – Dm7 – G7 – Cmaj7, a bar each.
    private static let progression = [
        Chord(voicing: [57, 60, 64, 67], root: 33),
        Chord(voicing: [53, 57, 60, 62], root: 38),
        Chord(voicing: [55, 59, 62, 65], root: 31),
        Chord(voicing: [52, 55, 59, 60], root: 36),
    ]
    private static let leadPhrase = [76, 74, 72, 69, 72, 74, 76, 79]

    /// The notes on absolute sixteenth `step`, which sounds at `time`.
    static func notes(atStep step: Int, time: Double) -> [TunnelNote] {
        let inBar = step % stepsPerBar
        let bar = (step / stepsPerBar) % bars
        let chord = progression[bar % progression.count]
        var out: [TunnelNote] = []
        func add(_ role: Role, _ sound: TunnelNote.Sound, _ velocity: Float, _ steps: Double) {
            out.append(TunnelNote(role: role, sound: sound, velocity: velocity, duration: steps * stepSeconds, time: time))
        }

        if inBar % 4 == 0 { add(.drums, .hit(.kick), 0.95, 1) }
        if inBar == 4 || inBar == 12 { add(.drums, .hit(.clap), 0.85, 1) }
        if inBar % 4 == 2 { add(.drums, .hit(.ohh), 0.6, 1) }
        if inBar % 4 == 2 { add(.chords, .pitched(chord.voicing), 0.75, 1.5) }
        if inBar % 2 == 0 {
            let octave = (inBar / 2) % 2 == 1 ? 12 : 0
            add(.bass, .pitched([chord.root + octave]), 0.85, 1.6)
        }
        if bar >= 4 {
            let tones = chord.voicing + chord.voicing.map { $0 + 12 }
            add(.arp, .pitched([tones[inBar % tones.count]]), 0.55 + Float(inBar % 4 == 0 ? 0.25 : 0), 1)
        }
        if bar >= 8, inBar % 4 == 0 {
            add(.lead, .pitched([leadPhrase[(bar * 4 + inBar / 4) % leadPhrase.count]]), 0.8, 3)
        }
        return out
    }

    /// How loud the loop is at `step`: it builds as parts come in, with a slow swell on top.
    static func energy(atStep step: Int) -> Float {
        let bar = Double(step) / Double(stepsPerBar)
        let phrase = bar.truncatingRemainder(dividingBy: Double(bars))
        let parts: Double = phrase < 4 ? 0.3 : (phrase < 8 ? 0.45 : 0.6)
        return Float(parts + 0.15 * sin(bar / Double(bars) * 2 * .pi))
    }
}

extension DiscoLoop {
    /// Posts the loop into a `TunnelInput` ahead of time, step by step, the way the audio engine will: each
    /// step's notes carry the time they sound, and arrive before it.
    struct Player {
        /// When step 0 sounds, on the input's clock.
        let start: Double
        private var nextStep = 0

        init(start: Double) {
            self.start = start
        }

        /// Posts every step that sounds by `horizon`, and the loop's energy at each.
        mutating func post(through horizon: Double, into input: TunnelInput) {
            while start + Double(nextStep) * DiscoLoop.stepSeconds <= horizon {
                let time = start + Double(nextStep) * DiscoLoop.stepSeconds
                for note in DiscoLoop.notes(atStep: nextStep, time: time) { input.play(note) }
                input.setEnergy(DiscoLoop.energy(atStep: nextStep))
                nextStep += 1
            }
        }
    }
}
