// src/input/pitch.test.ts, ported. (Its lyrics-to-vowels case belongs to the audio layer and isn't here.)
import Foundation
import LumoraCore
import Testing
@testable import LumoraInput

private let sr = 48000.0

private func tone(_ hz: Double, length: Int = 2048, harmonics: [Double] = [1, 0.5, 0.25]) -> [Float] {
    (0..<length).map { i in
        Float(harmonics.enumerated().reduce(0.0) { s, h in s + h.element * sin(2 * .pi * hz * Double(h.offset + 1) * Double(i) / sr) } * 0.3)
    }
}

/// The Park-Miller generator the web tests use, scaled to ±amp/2.
private struct ParkMiller {
    var seed: Int
    mutating func next() -> Double {
        seed = (seed * 16807) % 2_147_483_647
        return Double(seed) / 2_147_483_647
    }
}

private func cents(_ a: Double, _ b: Double) -> Double { abs(1200 * log2(a / b)) }

@Suite("Pitch (pitch.test.ts)")
struct PitchTests {
    @Test(arguments: [110, 132.3, 196, 293.7, 440, 784])
    func findsThePitchOfAVoiceLikeTone(hz: Double) throws {
        let found = try #require(detectPitch(tone(hz), sampleRate: sr))
        #expect(cents(found, hz) < 10)
    }

    /// A voice whose octave overtone is stronger than its fundamental: common on a man's notes around G3. The first
    /// live melody jumped to G4 and back this way.
    @Test(arguments: [165, 185, 196, 208, 220])
    func aStrongOctaveOvertoneDoesNotReadAnOctaveHigh(hz: Double) throws {
        let voice = tone(hz, harmonics: [0.45, 1, 0.15, 0.2])
        #expect(cents(try #require(detectPitch(voice, sampleRate: sr)), hz) < 10)
        #expect(cents(try #require(detectPitch(voice, sampleRate: sr, octaveSlack: .infinity)), hz * 2) < 50) // the web app's rule
    }

    /// Music under the voice shares a longer period with it, which must not become the note.
    @Test(arguments: musicBelow)
    func lowerMusicInTheMicDoesNotPullTheNoteDown(_ music: (name: String, ratio: Double, dB: Double)) throws {
        let gain = Float(pow(10, music.dB / 20))
        for hz in [220, 293.7, 440, 659.3] {
            let heard = zip(tone(hz), tone(hz * music.ratio)).map { $0 + $1 * gain }
            #expect(cents(try #require(detectPitch(heard, sampleRate: sr)), hz) < 50, "\(hz) Hz")
        }
    }

    private static let musicBelow: [(name: String, ratio: Double, dB: Double)] = [
        ("a fourth", 0.75, -8), ("a fifth", 2.0 / 3, -8), ("two octaves", 0.25, -8), ("an octave", 0.5, -12),
    ]

    @Test func noiseHasNoPitch() {
        var rnd = ParkMiller(seed: 1)
        let noise = (0..<2048).map { _ in Float((rnd.next() - 0.5) * 0.5) }
        #expect(detectPitch(noise, sampleRate: sr) == nil)
    }

    @Test func splitsAPhraseAtPitchChangesAndSilence() {
        var seg = NoteSegmenter()
        func frames(_ hz: Double?, _ from: Double, _ to: Double) {
            var t = from
            while t < to {
                _ = seg.push(PitchFrame(time: t, hz: hz, level: hz == nil ? 0 : 0.1))
                t += 0.012
            }
        }
        frames(293.7, 0, 0.3) // D4
        frames(293.7 * pow(2, 3.0 / 12), 0.3, 0.5) // F4
        frames(nil, 0.5, 0.6)
        frames(440, 0.6, 0.9) // A4
        seg.flush(at: 0.9)
        #expect(seg.notes.map { jsRound($0.midi) } == [62, 65, 69])
    }

    @Test func ignoresShortBlips() {
        var seg = NoteSegmenter()
        _ = seg.push(PitchFrame(time: 0, hz: 300, level: 0.1))
        _ = seg.push(PitchFrame(time: 0.012, hz: 300, level: 0.1))
        seg.flush(at: 0.03)
        #expect(seg.notes.isEmpty)
    }

    private func note(_ start: Double, _ end: Double, _ midi: Double, level: Double = 0.1) -> SungNote {
        SungNote(start: start, end: end, midi: midi, hz: 0, level: level)
    }

    @Test func snapsToTheGridAt122BPM() {
        let step = 60.0 / 122 / 4
        let out = quantize([note(10 + step * 0.1, 10 + step * 2.1, 62.2), note(10 + step * 4.2, 10 + step * 5, 64.6)], start: 10, bpm: 122, totalSteps: 64)
        #expect(out.map { [$0.step, $0.len, $0.midi] } == [[0, 2, 62], [4, 1, 65]])
    }

    @Test func dropsNotesOutsideTheTakeAndTrimsOverlaps() {
        let step = 60.0 / 120 / 4
        let out = quantize([note(-1, -0.5, 60), note(0, step * 4, 60), note(step * 2, step * 3, 62), note(100, 101, 64)], start: 0, bpm: 120, totalSteps: 16)
        #expect(out.map { [$0.step, $0.len] } == [[0, 2], [2, 1]])
    }

    @Test func dropsNotesFarQuieterThanTheSinger() {
        let out = quantize([note(0, 0.4, 67, level: 0.05), note(0.5, 0.9, 40, level: 0.004), note(1, 1.4, 69, level: 0.03)], start: 0, bpm: 120, totalSteps: 16)
        #expect(out.map(\.midi) == [67, 69])
    }

    @Test func labelsNoteLengthsLikeTheHUD() {
        #expect(beatLabel(1) == "1/16")
        #expect(beatLabel(2) == "1/8")
        #expect(beatLabel(3) == "1/8.")
        #expect(beatLabel(8) == "1/2")
    }

    // MARK: a voice the mic hears over the music

    /// A sung note with vibrato and harmonics, plus chords bleeding from the speakers, plus noise.
    private func sung(_ t0: Double, _ hz: Double, voice: Double, music: Double) -> [Float] {
        var rnd = ParkMiller(seed: max(1, Int((t0 * 1e6).rounded(.down))))
        return (0..<2048).map { i in
            let t = t0 + Double(i) / sr
            let phase = 2 * .pi * hz * (t - 0.0175 * cos(2 * .pi * 5.5 * t) / (2 * .pi * 5.5))
            var v = 0.0
            for h in 1...8 { v += sin(phase * Double(h) + Double(h)) / (Double(h) * 1.3) }
            var m = 0.0
            for f in [110, 130.8, 164.8, 261.6, 329.6] { m += sin(2 * .pi * f * t) * 0.3 + sin(4 * .pi * f * t) * 0.1 }
            return Float(voice * v * 0.4 + music * m * 0.3 + 0.008 * (rnd.next() - 0.5))
        }
    }

    @Test(arguments: [
        // Low notes read less precisely (fewer periods per frame); each note's median still lands right.
        ("a quiet G3", 196.0, 0.02, 0.005, 0.5, 0.85),
        ("a quiet E4", 329.6, 0.02, 0.005, 0.5, 0.85),
        ("a quiet A2", 110, 0.02, 0.005, 1, 0.75),
        ("a high A4", 440, 0.03, 0.01, 0.5, 0.85),
        ("G3 through heavy music bleed", 196, 0.05, 0.04, 0.5, 0.85),
    ])
    func hearsAVoiceOverTheMusicWithoutOctaveErrors(_ c: (String, Double, Double, Double, Double, Double)) {
        let (_, hz, voice, music, tolerance, share) = c
        let off = (0..<100).map { k in voicedPitch(sung(Double(k) * 0.012, hz, voice: voice, music: music), sampleRate: sr).map { 12 * log2($0 / hz) } }
        let right = Double(off.filter { $0 != nil && abs($0!) < tolerance }.count) / 100
        let octaveOff = Double(off.filter { $0 != nil && abs(abs($0!) - 12) < 0.5 }.count) / 100
        #expect(right > share)
        #expect(octaveOff < 0.05)
    }

    @Test func hearsNothingInSilenceOrBreath() {
        var rnd = ParkMiller(seed: 7)
        #expect(voicedPitch([Float](repeating: 0, count: 2048), sampleRate: sr) == nil)
        for amp in [0.012, 0.034] { // RMS ~0.0035 and ~0.01
            let breath = (0..<2048).map { _ in Float((rnd.next() - 0.5) * amp) }
            #expect(voicedPitch(breath, sampleRate: sr) == nil)
        }
    }

    @Test func roundsLikeJavaScript() {
        #expect(jsRound(-0.5) == 0)
        #expect(jsRound(0.5) == 1)
        #expect(jsRound(-1.5) == -1)
        #expect(jsRound(0.49999999999999994) == 0)
        #expect(jsRound(2.4) == 2)
    }

    @Test func theTrackerKeepsTimeAcrossChunks() {
        var tracker = PitchTracker(sampleRate: 48000, origin: 5)
        #expect(tracker.push([Float](repeating: 0, count: 2047)).isEmpty)
        let first = tracker.push([0])
        #expect(first.map(\.time) == [5 + 2048.0 / 48000])
        let more = tracker.push([Float](repeating: 0, count: 576 * 3))
        #expect(more.count == 3)
        #expect(close(more.last!.time, 5 + Double(2048 + 576 * 3) / 48000))
    }
}
