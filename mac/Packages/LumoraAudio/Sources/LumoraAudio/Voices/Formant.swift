// A formant "singer" (vocal.ts): a buzzy source shaped by vowel resonances, gliding between notes. It
// sings the vowels of the words you sang, one syllable per note: closer to a vocoder than a person, but
// it follows your melody and your words.
import Foundation
import Synchronization

enum Vowel: UInt8, Sendable { case a, e, i, o, u }

/// Words -> the vowel of each syllable (vowels.ts). Rough English spelling rules, good enough to make
/// "getting on the moon" sound like e-i-o-uh-u rather than one long "ah".
func lyricsToVowels(_ lyrics: String) -> [Vowel] {
    let groups: [(String, Vowel)] = [
        ("^(oo|ou|ew|ue|u)", .u), ("^(ee|ea|ie|ey|i|y)", .i), ("^(ai|ay|ei|e)", .e),
        ("^(oa|ow|oi|oy|o|au|aw)", .o), ("^a", .a),
    ]
    var vowels: [Vowel] = []
    let words = lyrics.lowercased().split { !("a"..."z").contains($0) && $0 != "'" }
    for raw in words {
        let word = raw.replacingOccurrences(of: "'", with: "")
        if word.isEmpty { continue }
        // A trailing silent "e" isn't a syllable ("moon" vs "time").
        let body = word.count > 3 && word.range(of: "[^aeiouy]e$", options: .regularExpression) != nil
            ? String(word.dropLast()) : word
        var found = false
        var rest = Substring(body)
        while let r = rest.range(of: "[aeiouy]+", options: .regularExpression) {
            let g = String(rest[r])
            vowels.append(groups.first { g.range(of: $0.0, options: .regularExpression) != nil }?.1 ?? .a)
            rest = rest[r.upperBound...]
            found = true
        }
        if !found { vowels.append(.a) }
    }
    return vowels.isEmpty ? [.a] : vowels
}

/// The singer's register: which formant table, and a choir of three detuned voices.
enum Register: Sendable { case female, male, choir }

/// [frequency Hz, level dB] for the first four formants (classic soprano and tenor tables).
private let femaleFormants: [Vowel: [(Double, Double)]] = [
    .a: [(800, 0), (1150, -6), (2900, -32), (3900, -20)],
    .e: [(350, 0), (2000, -20), (2800, -15), (3600, -40)],
    .i: [(270, 0), (2140, -12), (2950, -26), (3900, -26)],
    .o: [(450, 0), (800, -11), (2830, -22), (3800, -22)],
    .u: [(325, 0), (700, -16), (2700, -35), (3800, -40)],
]
private let maleFormants: [Vowel: [(Double, Double)]] = [
    .a: [(650, 0), (1080, -6), (2650, -7), (2900, -8)],
    .e: [(400, 0), (1700, -14), (2600, -12), (3200, -14)],
    .i: [(290, 0), (1870, -15), (2800, -18), (3250, -20)],
    .o: [(400, 0), (800, -10), (2600, -12), (2800, -12)],
    .u: [(350, 0), (600, -20), (2700, -17), (2900, -14)],
]
private let bandwidths: [Double] = [80, 90, 120, 130]

final class FormantVoice: InstrumentDSP {
    /// The words to take vowels from; written off the render thread, read with a try-lock on it.
    let vowels = Mutex<[Vowel]>([.a])

    private let sr: Double
    private let table: [Vowel: [(Double, Double)]]
    private let qs: [Double]
    private var oscs = [Oscillator](repeating: Oscillator(), count: 3)
    private var vibratos: [LFO] = []
    private let detunes: [Double]
    private var noise = Noise(seed: 0xB2EA)
    private let breath: Float
    private var pitch = Smoothed(220)
    private var amp = Smoothed(0)
    private var formantFreqs: [Smoothed]
    private var formantLevels: [Smoothed]
    private var filters = [Biquad](repeating: Biquad(), count: 4)
    private var filterCountdown = 0
    private var silenceIn = -1
    private var lastVowel: Vowel = .a
    private let output: Float = 1.2

    init(_ register: Register, sampleRate sr: Double) {
        self.sr = sr
        table = register == .male ? maleFormants : femaleFormants
        detunes = register == .choir ? [-12, 0, 11] : [0]
        breath = register == .male ? 0.02 : 0.05
        vibratos = detunes.map { LFO(frequency: 5.3 + $0 / 40) }
        let formantScale = register == .male ? 1.0 : 1.04
        let a = table[.a]!
        // Tone sets each band's Q once, from the "a" vowel; later vowels only move its frequency.
        qs = (0..<4).map { a[$0].0 / bandwidths[$0] * 0.9 }
        formantFreqs = (0..<4).map { Smoothed(a[$0].0 * formantScale) }
        formantLevels = (0..<4).map { Smoothed(dbToGain(a[$0].1)) }
        pitch.setTime(0.022, sampleRate: sr)
        amp.setTime(0.018, sampleRate: sr)
        for i in 0..<4 {
            formantFreqs[i].setTime(0.03, sampleRate: sr)
            formantLevels[i].setTime(0.03, sampleRate: sr)
            filters[i].set(.bandpass, frequency: formantFreqs[i].value, q: qs[i], sampleRate: sr)
        }
    }

    func setLyrics(_ lyrics: String?) {
        let v = lyricsToVowels(lyrics ?? "")
        vowels.withLock { $0 = v }
    }

    func note(midi: Int, velocity: Float, durationFrames: Int, index: Int) {
        pitch.target = Pitch.hz(Double(midi))
        let vowel = vowels.withLockIfAvailable { $0[index % $0.count] } ?? lastVowel
        lastVowel = vowel
        let bands = table[vowel]!
        for i in 0..<4 {
            formantFreqs[i].target = bands[i].0
            formantLevels[i].target = dbToGain(bands[i].1)
        }
        amp.setTime(0.018, sampleRate: sr)
        amp.target = 0.25 + Double(velocity) * 0.75
        // vocal.ts lets go at 92% of the note (at least 50 ms), with a 50 ms time constant.
        silenceIn = max(Int(0.05 * sr), Int(Double(durationFrames) * 0.92))
    }

    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        let voices = detunes.count
        for f in 0..<frames {
            if silenceIn >= 0 {
                if silenceIn == 0 {
                    amp.setTime(0.05, sampleRate: sr)
                    amp.target = 0
                }
                silenceIn -= 1
            }
            let a = amp.next()
            if a < 1e-5 && amp.target == 0 { continue }
            let hz = pitch.next()
            var src: Float = 0
            for v in 0..<voices {
                // ±22 cents of vibrato around each voice's detune.
                let cents = detunes[v] + 22 * (2 * vibratos[v].next(sampleRate: sr) - 1)
                src += oscs[v].next(.sawtooth, increment: hz * pow(2, cents / 1200) / sr)
            }
            src += noise.pink() * breath
            src *= 0.5
            if filterCountdown == 0 {
                for i in 0..<4 { filters[i].set(.bandpass, frequency: formantFreqs[i].value, q: qs[i], sampleRate: sr) }
                filterCountdown = 16
            }
            filterCountdown -= 1
            var sum: Float = 0
            for i in 0..<4 {
                _ = formantFreqs[i].next()
                sum += filters[i].process(src) * Float(formantLevels[i].next())
            }
            let out = sum * Float(a) * output
            left[f] += out
            right[f] += out
        }
    }
}
