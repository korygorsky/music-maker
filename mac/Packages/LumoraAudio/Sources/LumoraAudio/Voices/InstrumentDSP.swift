// What a track's instrument is to the render thread, and which DSP plays each schema instrument
// (the native `VOICES` table from instruments.ts).

/// One track's instrument. Lives on the render thread once handed over: every call comes from there.
/// Events arrive at the exact frame they start; `render` adds the next block of sound into the buffers.
protocol InstrumentDSP: AnyObject {
    /// Plays `midi` now and releases it after `durationFrames`. `index` is the note's position in a sung take.
    func note(midi: Int, velocity: Float, durationFrames: Int, index: Int)
    /// Plays a drum or percussion hit now.
    func hit(_ hit: DrumHit, velocity: Float)
    /// Adds `frames` of sound into `left` and `right`.
    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int)
}

extension InstrumentDSP {
    func note(midi: Int, velocity: Float, durationFrames: Int, index: Int) {}
    func hit(_ hit: DrumHit, velocity: Float) {}
}

/// Instruments that sound above the written note (a whistle sits an octave up), in semitones.
let soundsUp: [Instrument: Int] = [.whistle: 12]

/// The synthesized sound for every instrument. Exhaustive: a new instrument without a voice won't compile.
/// Instruments with recorded samples still need one: it plays until the samples load, and whenever they can't.
func makeSynth(_ instrument: Instrument, sampleRate sr: Double) -> InstrumentDSP {
    switch instrument {
    case .synth:
        PolySynth(.synth(osc: .fatSawtooth(count: 3, spread: 24), env: Env(0.01, 0.3, 0.55, 0.35)), level: 0.22, sampleRate: sr)
    case .organ:
        // Drawbar-style: fundamental plus a stack of upper harmonics, near-instant attack, no decay.
        PolySynth(.synth(osc: .custom(Wavetable(partials: [1, 0.75, 0.55, 0, 0.35, 0, 0.2, 0, 0.12])),
                         env: Env(0.006, 0.05, 0.95, 0.06)), level: 0.2, sampleRate: sr)
    case .house_piano:
        // M1-style: bright FM attack that decays fast into a thinner body.
        PolySynth(.fm(harmonicity: 2, modulationIndex: 4, carrier: .sine, modulator: .triangle,
                      env: Env(0.002, 1.1, 0.08, 0.5), modEnv: Env(0.002, 0.35, 0.05, 0.3)), level: 0.32, sampleRate: sr)
    case .electric_piano:
        PolySynth(.fm(harmonicity: 1, modulationIndex: 2.2, carrier: .sine, modulator: .square,
                      env: Env(0.003, 1.6, 0.25, 0.7), modEnv: Env(0.002, 0.5, 0.1, 0.4)), level: 0.3, sampleRate: sr)
    case .strings:
        PolySynth(.synth(osc: .fatSawtooth(count: 4, spread: 30), env: Env(0.35, 0.2, 0.85, 1.2)), level: 0.16, sampleRate: sr)
    case .pad:
        PolySynth(.am(harmonicity: 1.5, carrier: .sine, modulator: .square,
                      env: Env(0.7, 0.4, 0.9, 2), modEnv: Env(0.5, 0, 1, 0.5)), level: 0.22, sampleRate: sr)
    case .pluck:
        PolySynth(.synth(osc: .triangle, env: Env(0.001, 0.22, 0, 0.2)), level: 0.35, sampleRate: sr)
    case .brass:
        PolySynth(.synth(osc: .sawtooth, env: Env(0.06, 0.2, 0.7, 0.25)), level: 0.2, sampleRate: sr)
    case .sparkle:
        PolySynth(.synth(osc: .custom(Wavetable(partials: [1, 0, 0.3, 0, 0.1])), env: Env(0.002, 0.18, 0.05, 0.25)),
                  level: 0.35, sampleRate: sr)
    case .bell:
        PolySynth(.fm(harmonicity: 3.01, modulationIndex: 10, carrier: .sine, modulator: .square,
                      env: Env(0.001, 0.9, 0, 0.8), modEnv: Env(0.001, 0.4, 0, 0.4)), level: 0.25, sampleRate: sr)

    case .synth_bass:
        MonoSynth(MonoPatch(osc: .sawtooth, q: 2, rolloff: -24, env: Env(0.004, 0.25, 0.5, 0.1),
                            filterEnv: FilterEnv(Env(0.002, 0.2, 0.25, 0.2), base: 110, octaves: 3.5)),
                  level: 0.5, sampleRate: sr)
    case .live_bass:
        // Finger-style electric: round triangle, quick thump, short release so notes don't smear.
        MonoSynth(MonoPatch(osc: .triangle, q: 1, rolloff: -24, env: Env(0.006, 0.35, 0.55, 0.07),
                            filterEnv: FilterEnv(Env(0.003, 0.16, 0.4, 0.2), base: 180, octaves: 2.6)),
                  level: 0.75, sampleRate: sr)
    case .sub_bass:
        MonoSynth(MonoPatch(osc: .sine, env: Env(0.01, 0.2, 0.9, 0.15), filterEnv: FilterEnv(base: 300, octaves: 0)),
                  level: 0.7, sampleRate: sr)
    case .acid_bass:
        MonoSynth(MonoPatch(osc: .sawtooth, q: 12, rolloff: -24, env: Env(0.002, 0.2, 0.3, 0.05),
                            filterEnv: FilterEnv(Env(0.002, 0.14, 0.05, 0.1), base: 180, octaves: 4.2), portamento: 0.03),
                  level: 0.4, sampleRate: sr)
    case .slap_bass:
        MonoSynth(MonoPatch(osc: .square, q: 3, rolloff: -24, env: Env(0.002, 0.15, 0.35, 0.06),
                            filterEnv: FilterEnv(Env(0.001, 0.08, 0.2, 0.1), base: 300, octaves: 4)),
                  level: 0.38, sampleRate: sr)

    case .saw_lead:
        MonoSynth(MonoPatch(osc: .fatSawtooth(count: 2, spread: 14), env: Env(0.01, 0.2, 0.7, 0.2),
                            filterEnv: FilterEnv(Env(0.01, 0.3, 0.6, 0.3), base: 800, octaves: 2.5), portamento: 0.04,
                            vibrato: true), level: 0.3, sampleRate: sr)
    case .square_lead:
        MonoSynth(MonoPatch(osc: .square, env: Env(0.01, 0.15, 0.6, 0.15), filterEnv: FilterEnv(base: 1200, octaves: 2),
                            portamento: 0.03, vibrato: true), level: 0.25, sampleRate: sr)
    case .flute:
        MonoSynth(MonoPatch(osc: .custom(Wavetable(partials: [1, 0.15, 0.05])), env: Env(0.08, 0.1, 0.85, 0.25),
                            filterEnv: FilterEnv(base: 3000, octaves: 0), portamento: 0.05, vibrato: true),
                  level: 0.5, sampleRate: sr)
    case .whistle:
        MonoSynth(MonoPatch(osc: .sine, env: Env(0.04, 0.1, 0.9, 0.2), filterEnv: FilterEnv(base: 5000, octaves: 0),
                            portamento: 0.06, vibrato: true), level: 0.45, sampleRate: sr)

    case .female_vocal: FormantVoice(.female, sampleRate: sr)
    case .male_vocal: FormantVoice(.male, sampleRate: sr)
    case .choir: FormantVoice(.choir, sampleRate: sr)

    case .kit_808: DrumKit(.kit_808, sampleRate: sr)
    case .kit_909: DrumKit(.kit_909, sampleRate: sr)
    case .kit_live: DrumKit(.kit_live, sampleRate: sr)
    case .kit_disco: DrumKit(.kit_disco, sampleRate: sr)

    case .tambourine: Percussion(.tambourine, sampleRate: sr)
    case .shaker: Percussion(.shaker, sampleRate: sr)
    case .clap: Percussion(.clap, sampleRate: sr)
    case .cowbell: Percussion(.cowbell, sampleRate: sr)
    case .conga: Percussion(.conga, sampleRate: sr)
    case .rimshot: Percussion(.rimshot, sampleRate: sr)
    case .open_hat: Percussion(.open_hat, sampleRate: sr)
    }
}

/// An envelope's attack, decay, sustain and release, as Tone writes them.
struct Env: Sendable {
    var a, d, s, r: Double
    init(_ a: Double, _ d: Double, _ s: Double, _ r: Double) {
        self.a = a; self.d = d; self.s = s; self.r = r
    }

    func make(_ sampleRate: Double) -> ADSR {
        var env = ADSR(attack: a, decay: d, sustain: s, release: r)
        env.prepare(sampleRate: sampleRate)
        return env
    }

    /// Tone's `Envelope` defaults, for the parts a patch leaves out.
    static let toneDefault = Env(0.01, 0.1, 0.5, 1)
}
