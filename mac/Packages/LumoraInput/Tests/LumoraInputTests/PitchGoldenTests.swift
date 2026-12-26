// The pitch tracker against golden files. The signals (Golden/frames.f32, Audio/*.wav) and the first expected
// values (Golden/pitch.json) were recorded from pitch.ts in the web app this replaced. `LUMORA_RECORD=1 swift test`
// writes what Swift computes over the expected values that no longer match; the signals are never rewritten.
// Tolerances:
// - Pitch (Hz), RMS and meter: 1e-12 relative (measured: every case is within 1e-14). Both sides read the same
//   Float32 samples and sum in doubles; only the order of the additions differs (vDSP sums in SIMD lanes), which
//   moves the last bit or two of an RMS.
// - Whether a frame has a pitch at all: exactly.
// - Segmenter notes: 1e-12 on times, MIDI and levels; the same notes, in the same order, exactly.
// - The quantizer (steps, lengths, MIDI): exactly. Velocity: 1e-12.
// A record run leaves a value that is within its tolerance as it is, so it rewrites only what really changed.
//
// The web app's segmenter ended a note at the first frame with no pitch; ours rides over short gaps. So the goldens
// run with `maxLostFrames: 0`, which is the web app's rule; HeldNoteTests covers the gaps. In the same way the frame
// goldens run with `octaveSlack: .infinity`, since ours corrects octave slips; the phrases read the same either way.
import Foundation
import GoldenRecorder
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

    /// pitch.json in the source tree, where a record run writes.
    static let file = GoldenFile("pitch.json")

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

func same(_ a: PitchFrame, _ b: PitchFrame) -> Bool { close(a.time, b.time) && close(a.hz, b.hz) && close(a.level, b.level) }

// MARK: - What Swift computed, as pitch.json writes it

private func json(_ x: Double?) -> JSONValue { x.map(JSONValue.number) ?? .null }

private func json(_ n: SungNote?) -> JSONValue {
    guard let n else { return .null }
    return .object([JSONMember("start", json(n.start)), JSONMember("end", json(n.end)), JSONMember("midi", json(n.midi)), JSONMember("hz", json(n.hz)), JSONMember("level", json(n.level))])
}

func json(_ notes: [MelodyNote]) -> JSONValue {
    .array(notes.map { n in
        .object([JSONMember("step", json(Double(n.step))), JSONMember("len", json(Double(n.len))), JSONMember("midi", json(Double(n.midi))), JSONMember("velocity", json(n.velocity))])
    })
}

private func json(_ f: PitchFrame) -> JSONValue { .array([json(f.time), json(f.hz), json(f.level)]) }

/// What one push into the segmenter gave: the note it finished, if any, and the note it is in the middle of.
private struct Push {
    var note: SungNote?
    var current: (midi: Double, start: Double)?

    var json: JSONValue {
        let current: JSONValue = current.map { .object([JSONMember("midi", .number($0.midi)), JSONMember("start", .number($0.start))]) } ?? .null
        return .object([JSONMember("note", LumoraInputTests.json(note)), JSONMember("current", current)])
    }
}

@Suite("Pitch goldens", .saves(PitchGolden.file))
struct PitchGoldenTests {
    let golden = PitchGolden.shared

    /// Expects a golden value to match; a record run writes `actual` over it instead of failing.
    private func expect(_ matches: Bool, at path: GoldenStep..., is actual: @autoclosure () -> JSONValue, _ comment: @autoclosure () -> Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
        PitchGolden.file.expect(matches, at: path, recording: actual(), comment(), sourceLocation: sourceLocation)
    }

    /// Expects a list to match the golden one item by item. A record run rewrites the items that don't match,
    /// or the whole list when it has a different number of items.
    private func expectList<Actual, Expected>(
        _ actual: [Actual],
        _ expected: [Expected],
        at path: GoldenStep...,
        same: (Actual, Expected) -> Bool,
        json: (Actual) -> JSONValue,
        _ what: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        guard actual.count == expected.count else {
            PitchGolden.file.expect(false, at: path, recording: .array(actual.map(json)), "\(what): \(actual.count) ≠ expected \(expected.count)", sourceLocation: sourceLocation)
            return
        }
        for (i, (a, b)) in zip(actual, expected).enumerated() {
            PitchGolden.file.expect(same(a, b), at: path + [.index(i)], recording: json(a), "\(what) \(i): \(a) vs \(b)", sourceLocation: sourceLocation)
        }
    }

    @Test func theTrackerFramesLikeTheGoldens() {
        expect(golden.window == PitchTracker.window, at: "window", is: .number(Double(PitchTracker.window)))
        expect(golden.hopSeconds == PitchTracker.hopSeconds, at: "hopSeconds", is: .number(PitchTracker.hopSeconds))
    }

    @Test(arguments: PitchGolden.shared.frames.map(\.name))
    func frame(named name: String) {
        let i = golden.frames.firstIndex { $0.name == name }!
        let c = golden.frames[i]
        let buf = Array(PitchGolden.samples[c.offset..<(c.offset + c.length)])
        let level = rms(buf)
        expect(close(level, c.rms), at: "frames", .index(i), "rms", is: json(level), "rms \(level) vs \(c.rms)")
        let pitch = detectPitch(buf, sampleRate: c.sampleRate, octaveSlack: .infinity)
        expect(close(pitch, c.detect), at: "frames", .index(i), "detect", is: json(pitch), "detectPitch")
        let voiced = voicedPitch(buf, sampleRate: c.sampleRate, level: level, octaveSlack: .infinity)
        expect(close(voiced, c.voiced), at: "frames", .index(i), "voiced", is: json(voiced), "voicedPitch")
        let measured = voicedPitch(buf, sampleRate: c.sampleRate, octaveSlack: .infinity)
        expect(close(measured, c.voiced), at: "frames", .index(i), "voiced", is: json(measured), "voicedPitch, measuring the level itself")
        expect(close(levelMeter(level), c.meter), at: "frames", .index(i), "meter", is: json(levelMeter(level)), "levelMeter")
        for (j, r) in c.ranges.enumerated() {
            let narrowed = detectPitch(buf, sampleRate: c.sampleRate, minHz: r.minHz, maxHz: r.maxHz, octaveSlack: .infinity)
            expect(close(narrowed, r.hz), at: "frames", .index(i), "ranges", .index(j), "hz", is: json(narrowed), "\(r.minHz)-\(r.maxHz) Hz")
        }
    }

    @Test func meterAndLabels() {
        for (i, row) in golden.levelMeter.enumerated() {
            expect(close(levelMeter(row[0]), row[1]), at: "levelMeter", .index(i), 1, is: json(levelMeter(row[0])), "level \(row[0])")
        }
        for (i, row) in golden.beatLabel.enumerated() {
            guard case let .number(steps) = row[0], case let .label(label) = row[1] else { Issue.record("bad row"); continue }
            expect(beatLabel(Int(steps)) == label, at: "beatLabel", .index(i), 1, is: .string(beatLabel(Int(steps))), "\(steps) steps")
        }
    }

    @Test(arguments: PitchGolden.shared.segmenter.map(\.name))
    func segmenter(named name: String) {
        let i = golden.segmenter.firstIndex { $0.name == name }!
        let c = golden.segmenter[i]
        var seg = c.jump.map { NoteSegmenter(jump: $0, minDuration: c.minDuration!, maxLostFrames: 0) } ?? NoteSegmenter(maxLostFrames: 0)
        // Each frame's push, and the note in progress after it.
        let pushed = c.frames.map { row in
            let note = seg.push(pitchFrame(row))
            return Push(note: note, current: seg.current().map { ($0.midi, $0.start) })
        }
        expectList(pushed, c.pushed, at: "segmenter", .index(i), "pushed", same: { got, want in
            same(got.note, want.note) && close(got.current?.midi, want.current?.midi) && close(got.current?.start, want.current?.start)
        }, json: \.json, "push")
        let flushed = seg.flush(at: c.flushAt)
        expect(same(flushed, c.flushed), at: "segmenter", .index(i), "flushed", is: json(flushed), "flush")
        expectList(seg.notes, c.notes, at: "segmenter", .index(i), "notes", same: { same($0, $1) }, json: { json($0) }, "note")
    }

    @Test(arguments: PitchGolden.shared.quantize.map(\.name))
    func quantizer(named name: String) {
        let i = golden.quantize.firstIndex { $0.name == name }!
        let c = golden.quantize[i]
        let out = quantize(c.notes.map(SungNote.init), start: c.start, bpm: c.bpm, totalSteps: c.totalSteps)
        expect(same(out, c.out), at: "quantize", .index(i), "out", is: json(out), "\(out) vs \(c.out)")
    }

    /// The whole pipeline over a sung phrase read from a WAV file: tracker, segmenter, quantizer.
    @Test(arguments: PitchGolden.shared.phrases.map(\.file))
    func phrase(file: String) throws {
        let p = golden.phrases.firstIndex { $0.file == file }!
        let c = golden.phrases[p]
        let audio = try AudioFileSamples(contentsOf: audioFixture(file))
        expect(audio.sampleRate == c.sampleRate, at: "phrases", .index(p), "sampleRate", is: json(audio.sampleRate))
        var tracker = PitchTracker(sampleRate: audio.sampleRate)
        expect(tracker.hop == c.hop, at: "phrases", .index(p), "hop", is: json(Double(tracker.hop)))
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
        expectList(frames, c.frames.map(pitchFrame), at: "phrases", .index(p), "frames", same: { same($0, $1) }, json: { json($0) }, "frame")
        var seg = NoteSegmenter(maxLostFrames: 0)
        for f in frames { _ = seg.push(f) }
        seg.flush(at: frames.last!.time)
        expectList(seg.notes, c.notes, at: "phrases", .index(p), "notes", same: { same($0, $1) }, json: { json($0) }, "note")
        for (t, take) in c.takes.enumerated() {
            let out = quantize(seg.notes, start: take.start, bpm: take.bpm, totalSteps: take.totalSteps)
            expect(same(out, take.out), at: "phrases", .index(p), "takes", .index(t), "out", is: json(out), "take at \(take.start)s, \(take.bpm) BPM: \(out) vs \(take.out)")
        }
    }
}

func audioFixture(_ name: String) -> URL {
    let parts = name.split(separator: ".")
    return Bundle.module.url(forResource: String(parts[0]), withExtension: String(parts[1]), subdirectory: "Audio")!
}
