// Sung pitch -> notes (src/input/pitch.ts). YIN finds the pitch of each audio frame; the segmenter groups frames
// into notes; the quantizer snaps them to the song's 16th-note grid. All pure, so it's tested without a mic.
//
// Parity: the TypeScript reads Float32 samples, sums in doubles and stores each lag's difference and normalized
// difference as Float32. This does the same, with the sums done by vDSP in double precision, so the results
// match the web app's to the last few bits (see the golden tests).
import Accelerate
import LumoraCore

/// Quietest frame treated as singing (RMS, about -48 dBFS). Low, since mics differ a lot and there's no auto gain.
public let minVoiceLevel = 0.004
/// How low a YIN dip must go to count as a pitch. A clean voice dips far lower; one sung over music bleeding
/// from the speakers often only gets to 0.2-0.35.
let dipLimit: Float = 0.4
/// Notes this much quieter than the loudest one in a take are bleed from the speakers, not the singer.
let bleedRatio = 1.0 / 8 // about -18 dB

/// The sung pitch of one frame (Hz), or nil when it isn't singing: too quiet, or not periodic enough.
public func voicedPitch(_ buf: [Float], sampleRate: Double, level: Double? = nil) -> Double? {
    if (level ?? rms(buf)) < minVoiceLevel { return nil }
    return detectPitch(buf, sampleRate: sampleRate)
}

/// YIN pitch detection (de Cheveigné & Kawahara): the bottom of the first dip under the limit. Always the first
/// dip, never the deepest: the dip at twice the period is often deeper, and would read an octave low.
/// Returns the pitch in Hz, or nil for unvoiced or silent frames.
public func detectPitch(_ buf: [Float], sampleRate: Double, minHz: Double = 70, maxHz: Double = 1100) -> Double? {
    let maxTau = min(Int((sampleRate / minHz).rounded(.down)), buf.count / 2)
    let minTau = max(2, Int((sampleRate / maxHz).rounded(.down)))
    if maxTau <= minTau { return nil }

    let x = vDSP.floatToDouble(buf)
    let window = buf.count - maxTau
    // diff[tau] = sum over the window of (x[i] - x[i + tau])^2, kept as Float32 like the web's Float32Array.
    var diff = [Float](repeating: 0, count: maxTau + 1)
    x.withUnsafeBufferPointer { p in
        let base = p.baseAddress!
        for tau in 1...maxTau {
            var sum = 0.0
            vDSP_distancesqD(base, 1, base + tau, 1, &sum, vDSP_Length(window))
            diff[tau] = Float(sum)
        }
    }
    // Cumulative mean normalized difference.
    var cmnd = [Float](repeating: 0, count: maxTau + 1)
    cmnd[0] = 1
    var running = 0.0
    for tau in 1...maxTau {
        running += Double(diff[tau])
        cmnd[tau] = running == 0 ? 1 : Float(Double(diff[tau]) * Double(tau) / running)
    }
    guard let tau = firstDip(cmnd, minTau: minTau, maxTau: maxTau) else { return nil }
    // Parabolic interpolation for sub-sample accuracy.
    let a = Double(cmnd[tau - 1])
    let b = Double(cmnd[tau])
    let c = Double(tau + 1 <= maxTau ? cmnd[tau + 1] : cmnd[tau])
    let denom = a - 2 * b + c
    let refined = denom != 0 ? Double(tau) + (a - c) / (2 * denom) : Double(tau)
    return sampleRate / refined
}

/// The bottom of the first dip under the limit, or nil if there is none.
private func firstDip(_ cmnd: [Float], minTau: Int, maxTau: Int) -> Int? {
    var t = minTau
    while t <= maxTau {
        if cmnd[t] < dipLimit {
            while t + 1 <= maxTau, cmnd[t + 1] < cmnd[t] { t += 1 }
            return t
        }
        t += 1
    }
    return nil
}

private func dbfs(_ level: Double) -> Double { 20 * log10(max(level, 1e-6)) }
private let meterFloor = dbfs(minVoiceLevel) // about -48 dBFS: where singing starts to count
private let meterTop = -12.0 // dBFS: a loud voice close to the mic

/// A level (RMS) as 0-1 for a meter, from the quietest singing that counts to a loud voice.
public func levelMeter(_ level: Double) -> Double {
    min(1, max(0, (dbfs(level) - meterFloor) / (meterTop - meterFloor)))
}

/// Root mean square of the samples, summed in double precision as JavaScript does.
public func rms(_ buf: [Float]) -> Double {
    if buf.isEmpty { return .nan } // 0 / 0, as in the web app
    let x = vDSP.floatToDouble(buf)
    return (vDSP.sumOfSquares(x) / Double(buf.count)).squareRoot()
}

/// One sung note, before it's put on the grid.
public struct SungNote: Equatable, Sendable {
    public var start: Double // seconds
    public var end: Double
    public var midi: Double // fractional: the median of the note's frames
    public var hz: Double
    public var level: Double // peak RMS

    public init(start: Double, end: Double, midi: Double, hz: Double, level: Double) {
        self.start = start
        self.end = end
        self.midi = midi
        self.hz = hz
        self.level = level
    }
}

/// What the tracker heard in one frame: the pitch, or nil when it isn't singing, and how loud it was.
public struct PitchFrame: Equatable, Sendable {
    public var time: Double
    public var hz: Double?
    public var level: Double

    public init(time: Double, hz: Double?, level: Double) {
        self.time = time
        self.hz = hz
        self.level = level
    }
}

/// Groups pitch frames into notes. A note ends when the pitch moves more than `jump` semitones away from where the
/// note settled, or is lost for longer than `maxGap` seconds; very short blips are dropped.
///
/// The tracker loses a real voice for a frame or a few in the middle of a held note, so a note carries on when its
/// pitch comes back within `maxGap`. The web app ended it at the first lost frame (`maxGap: 0`), which cut held
/// notes into pieces.
public struct NoteSegmenter: Sendable {
    /// The voiced frames of the note in progress, with their pitch as a (fractional) MIDI note.
    private var frames: [(time: Double, midi: Double, level: Double)] = []
    /// When the pitch of the note in progress was lost, until it comes back or the note ends. The note ends here,
    /// not when the wait is over.
    private var lostAt: Double?
    private var done: [SungNote] = []
    private let jump: Double
    private let minDuration: Double
    private let maxGap: Double

    /// The default `maxGap` lets a note through five lost frames (60 ms), with a little room for rounding.
    public init(jump: Double = 0.75, minDuration: Double = 0.06, maxGap: Double = 0.065) {
        self.jump = jump
        self.minDuration = minDuration
        self.maxGap = maxGap
    }

    /// Adds a frame. Returns the note it finished, if any.
    public mutating func push(_ frame: PitchFrame) -> SungNote? {
        guard let hz = frame.hz else {
            if frames.isEmpty { return nil }
            let lost = lostAt ?? frame.time
            lostAt = lost
            return frame.time - lost >= maxGap ? flush(at: frame.time) : nil
        }
        let voiced = (time: frame.time, midi: hzToMidi(hz), level: frame.level)
        let finished = carriesOn(voiced.midi, at: voiced.time) ? nil : flush(at: voiced.time)
        lostAt = nil
        frames.append(voiced)
        return finished
    }

    /// Whether a pitch heard now belongs to the note in progress. A note's first frames slide about as it settles,
    /// so they all count, unless the pitch was lost in between.
    private func carriesOn(_ midi: Double, at time: Double) -> Bool {
        if frames.isEmpty { return true }
        if let lostAt, time - lostAt > maxGap { return false }
        if frames.count < 3, lostAt == nil { return true }
        return abs(midi - median(frames.map(\.midi))) <= jump
    }

    /// Ends the note in progress, if any.
    @discardableResult
    public mutating func flush(at time: Double) -> SungNote? {
        let frames = self.frames
        let ended = lostAt ?? time
        self.frames = []
        lostAt = nil
        guard frames.count >= 2 else { return nil }
        let start = frames[0].time
        let end = max(ended, frames[frames.count - 1].time)
        if end - start < minDuration { return nil }
        let midi = median(frames.map(\.midi))
        let note = SungNote(start: start, end: end, midi: midi, hz: midiToHz(midi), level: frames.map(\.level).max()!)
        done.append(note)
        return note
    }

    /// The note being sung right now (for the live HUD).
    public func current() -> (midi: Double, start: Double)? {
        guard frames.count >= 2 else { return nil }
        return (median(frames.map(\.midi)), frames[0].time)
    }

    /// Every note finished so far.
    public var notes: [SungNote] { done }
}

/// Snaps sung notes onto a 16th grid that starts at `start` (seconds), keeps those inside `totalSteps`, drops
/// ones far quieter than the singer (bleed), and resolves overlaps so the result is a playable monophonic line.
public func quantize(_ notes: [SungNote], start: Double, bpm: Double, totalSteps: Int) -> [MelodyNote] {
    let stepSeconds = 60 / bpm / 4
    var out: [MelodyNote] = []
    let peak = max(0.0001, notes.map(\.level).max() ?? 0.0001)
    for n in notes {
        if n.level < peak * bleedRatio { continue }
        let step = jsRound((n.start - start) / stepSeconds)
        if step < 0 || step >= totalSteps { continue }
        let len = max(1, jsRound((n.end - n.start) / stepSeconds))
        let velocity = min(1, 0.45 + 0.55 * (n.level / peak))
        let midi = jsRound(n.midi)
        if let prev = out.last, prev.step == step {
            // Two notes landed on one step: keep the longer one.
            if len > prev.len { out[out.count - 1] = MelodyNote(step: step, len: len, midi: midi, velocity: velocity) }
            continue
        }
        if let prev = out.last, prev.step + prev.len > step { out[out.count - 1].len = step - prev.step }
        out.append(MelodyNote(step: step, len: min(len, totalSteps - step), midi: midi, velocity: velocity))
    }
    return out
}

/// "1/16", "1/8", "1/8.", "1/4"… for the HUD.
public func beatLabel(_ steps: Int) -> String {
    let table: [(Int, String)] = [(1, "1/16"), (2, "1/8"), (3, "1/8."), (4, "1/4"), (6, "1/4."), (8, "1/2"), (12, "1/2."), (16, "1/1")]
    var best = table[0]
    for entry in table where abs(entry.0 - steps) < abs(best.0 - steps) { best = entry }
    return best.1
}

/// JavaScript's Math.round: halves round up, toward +infinity (so -0.5 is 0, where Swift's rounding gives -1).
func jsRound(_ x: Double) -> Int {
    let down = x.rounded(.down)
    return Int(x - down >= 0.5 ? down + 1 : down) // not floor(x + 0.5), which rounds 0.49999999999999994 up
}

func median(_ xs: [Double]) -> Double {
    let s = xs.sorted()
    let mid = s.count / 2
    return s.count % 2 == 1 ? s[mid] : (s[mid - 1] + s[mid]) / 2
}
