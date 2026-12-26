// Parity with the web app's src/input/pitch.ts, by golden files that scripts/input-golden.ts writes from the
// TypeScript itself. Tolerances:
// - Pitch (Hz), RMS and meter: 1e-12 relative (measured: every case is within 1e-14). Both sides read the same
//   Float32 samples and sum in doubles; only the order of the additions differs (vDSP sums in SIMD lanes), which
//   moves the last bit or two of an RMS.
// - Whether a frame has a pitch at all: exactly.
// - Segmenter notes: 1e-12 on times, MIDI and levels; the same notes, in the same order, exactly.
// - The quantizer (steps, lengths, MIDI): exactly. Velocity: 1e-12.
// The web app's segmenter ended a note at the first frame with no pitch; ours rides over short gaps. So the goldens
// run with `maxLostFrames: 0`, which is the web app's rule; HeldNoteTests covers the gaps. In the same way the frame
// goldens run with `octaveSlack: .infinity`, since ours corrects octave slips; the phrases read the same either way.
import Foundation
import LumoraCore
import Testing
@testable import LumoraInput

struct PitchGolden: Decodable {
    struct Range: Decodable { let minHz: Double; let maxHz: Double; let hz: Double? }
    struct Frame: Decodable {
        let name: String
        let sampleRate: Double
        let offset: Int
        let length: Int
        let rms: Double
        let detect: Double?
        let voiced: Double?
        let meter: Double
        let ranges: [Range]
    }
    struct Note: Decodable, CustomStringConvertible {
        let start: Double, end: Double, midi: Double, hz: Double, level: Double
        var description: String { "\(start)-\(end) midi \(midi) level \(level)" }
    }
    struct Current: Decodable { let midi: Double; let start: Double }
    struct Pushed: Decodable { let note: Note?; let current: Current? }
    struct Segmenter: Decodable {
        let name: String
        let jump: Double?
        let minDuration: Double?
        let frames: [[Double?]]
        let flushAt: Double
        let pushed: [Pushed]
        let flushed: Note?
        let notes: [Note]
    }
    struct Quantize: Decodable {
        let name: String
        let notes: [Note]
        let start: Double
        let bpm: Double
        let totalSteps: Int
        let out: [MelodyNote]
    }
    struct Take: Decodable { let start: Double; let bpm: Double; let totalSteps: Int; let out: [MelodyNote] }
    struct Phrase: Decodable {
        let file: String
        let sampleRate: Double
        let hop: Int
        let window: Int
        let frames: [[Double?]]
        let notes: [Note]
        let takes: [Take]
    }

    let window: Int
    let hopSeconds: Double
    let frames: [Frame]
    let levelMeter: [[Double]]
    let beatLabel: [[LabelOrNumber]]
    let segmenter: [Segmenter]
    let quantize: [Quantize]
    let phrases: [Phrase]

    enum LabelOrNumber: Decodable {
        case number(Double), label(String)
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let n = try? c.decode(Double.self) { self = .number(n) } else { self = .label(try c.decode(String.self)) }
        }
    }

    static let shared: PitchGolden = {
        let url = Bundle.module.url(forResource: "pitch", withExtension: "json", subdirectory: "Golden")!
        return try! JSONDecoder().decode(PitchGolden.self, from: Data(contentsOf: url))
    }()

    static let samples: [Float] = {
        let url = Bundle.module.url(forResource: "frames", withExtension: "f32", subdirectory: "Golden")!
        let data = try! Data(contentsOf: url)
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }()
}

extension SungNote {
    init(_ n: PitchGolden.Note) { self.init(start: n.start, end: n.end, midi: n.midi, hz: n.hz, level: n.level) }
}

func close(_ a: Double?, _ b: Double?, relative: Double = 1e-12) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case let (x?, y?): return x == y || abs(x - y) <= relative * max(abs(x), abs(y)) || (x.isNaN && y.isNaN)
    default: return false
    }
}

func same(_ a: SungNote?, _ b: PitchGolden.Note?) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case let (x?, y?):
        return close(x.start, y.start) && close(x.end, y.end) && close(x.midi, y.midi) && close(x.hz, y.hz) && close(x.level, y.level)
    default: return false
    }
}

func same(_ a: [MelodyNote], _ b: [MelodyNote]) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { x, y in
        x.step == y.step && x.len == y.len && x.midi == y.midi && close(x.velocity, y.velocity, relative: 1e-12)
    }
}

func pitchFrame(_ row: [Double?]) -> PitchFrame { PitchFrame(time: row[0]!, hz: row[1], level: row[2]!) }

@Suite("Pitch goldens (parity with pitch.ts)")
struct PitchGoldenTests {
    let golden = PitchGolden.shared

    @Test func theTrackerFramesLikeTheWebRecorder() {
        #expect(golden.window == PitchTracker.window)
        #expect(golden.hopSeconds == PitchTracker.hopSeconds)
    }

    @Test(arguments: PitchGolden.shared.frames.map(\.name))
    func frame(named name: String) {
        let c = golden.frames.first { $0.name == name }!
        let buf = Array(PitchGolden.samples[c.offset..<(c.offset + c.length)])
        let level = rms(buf)
        #expect(close(level, c.rms), "rms \(level) vs \(c.rms)")
        #expect(close(detectPitch(buf, sampleRate: c.sampleRate, octaveSlack: .infinity), c.detect), "detectPitch")
        #expect(close(voicedPitch(buf, sampleRate: c.sampleRate, level: level, octaveSlack: .infinity), c.voiced), "voicedPitch")
        #expect(close(voicedPitch(buf, sampleRate: c.sampleRate, octaveSlack: .infinity), c.voiced), "voicedPitch, measuring the level itself")
        #expect(close(levelMeter(level), c.meter), "levelMeter")
        for r in c.ranges {
            #expect(close(detectPitch(buf, sampleRate: c.sampleRate, minHz: r.minHz, maxHz: r.maxHz, octaveSlack: .infinity), r.hz), "\(r.minHz)-\(r.maxHz) Hz")
        }
    }

    @Test func meterAndLabels() {
        for row in golden.levelMeter { #expect(close(levelMeter(row[0]), row[1]), "level \(row[0])") }
        for row in golden.beatLabel {
            guard case let .number(steps) = row[0], case let .label(label) = row[1] else { Issue.record("bad row"); continue }
            #expect(beatLabel(Int(steps)) == label, "\(steps) steps")
        }
    }

    @Test(arguments: PitchGolden.shared.segmenter.map(\.name))
    func segmenter(named name: String) {
        let c = golden.segmenter.first { $0.name == name }!
        var seg = c.jump.map { NoteSegmenter(jump: $0, minDuration: c.minDuration!, maxLostFrames: 0) } ?? NoteSegmenter(maxLostFrames: 0)
        for (row, expected) in zip(c.frames, c.pushed) {
            let note = seg.push(pitchFrame(row))
            #expect(same(note, expected.note), "push at \(row[0]!): \(String(describing: note)) vs \(String(describing: expected.note))")
            let current = seg.current()
            #expect(close(current?.midi, expected.current?.midi) && close(current?.start, expected.current?.start), "current at \(row[0]!)")
        }
        #expect(same(seg.flush(at: c.flushAt), c.flushed), "flush")
        #expect(seg.notes.count == c.notes.count)
        for (a, b) in zip(seg.notes, c.notes) { #expect(same(a, b), "\(a) vs \(b)") }
    }

    @Test(arguments: PitchGolden.shared.quantize.map(\.name))
    func quantizer(named name: String) {
        let c = golden.quantize.first { $0.name == name }!
        let out = quantize(c.notes.map(SungNote.init), start: c.start, bpm: c.bpm, totalSteps: c.totalSteps)
        #expect(same(out, c.out), "\(out) vs \(c.out)")
    }

    /// The whole pipeline over a sung phrase read from a WAV file: tracker, segmenter, quantizer.
    @Test(arguments: PitchGolden.shared.phrases.map(\.file))
    func phrase(file: String) throws {
        let c = golden.phrases.first { $0.file == file }!
        let audio = try AudioFileSamples(contentsOf: audioFixture(file))
        #expect(audio.sampleRate == c.sampleRate)
        var tracker = PitchTracker(sampleRate: audio.sampleRate)
        #expect(tracker.hop == c.hop)
        // Fed in uneven chunks, the way a mic tap delivers them.
        var frames: [PitchFrame] = []
        var at = 0
        var chunk = 300
        while at < audio.samples.count {
            let end = min(audio.samples.count, at + chunk)
            frames += tracker.push(Array(audio.samples[at..<end]))
            at = end
            chunk = chunk == 300 ? 1024 : chunk == 1024 ? 97 : 300
        }
        #expect(frames.count == c.frames.count)
        for (got, row) in zip(frames, c.frames) {
            let want = pitchFrame(row)
            #expect(close(got.time, want.time) && close(got.hz, want.hz) && close(got.level, want.level), "frame at \(want.time): \(got) vs \(want)")
        }
        var seg = NoteSegmenter(maxLostFrames: 0)
        for f in frames { _ = seg.push(f) }
        seg.flush(at: frames.last!.time)
        #expect(seg.notes.count == c.notes.count)
        for (a, b) in zip(seg.notes, c.notes) { #expect(same(a, b), "\(a) vs \(b)") }
        for take in c.takes {
            let out = quantize(seg.notes, start: take.start, bpm: take.bpm, totalSteps: take.totalSteps)
            #expect(same(out, take.out), "take at \(take.start)s, \(take.bpm) BPM: \(out) vs \(take.out)")
        }
    }
}

func audioFixture(_ name: String) -> URL {
    let parts = name.split(separator: ".")
    return Bundle.module.url(forResource: String(parts[0]), withExtension: String(parts[1]), subdirectory: "Audio")!
}
