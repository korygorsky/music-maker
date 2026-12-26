// Held notes stay whole when the tracker loses the voice for a moment. The web app's segmenter cut them there; the
// first live take came back as ten pieces of two held notes, split by gaps of 10 to 50 ms.
import Foundation
import LumoraCore
import Testing
@testable import LumoraInput

/// Feeds frames 12 ms apart, the tracker's hop: each part is a MIDI pitch (nil: none heard) and a number of frames.
private func notes(_ parts: [(midi: Double?, frames: Int)], maxGap: Double? = nil) -> [SungNote] {
    var seg = maxGap.map { NoteSegmenter(maxGap: $0) } ?? NoteSegmenter()
    var k = 0
    for part in parts {
        for _ in 0..<part.frames {
            _ = seg.push(PitchFrame(time: Double(k) * 0.012, hz: part.midi.map(midiToHz), level: part.midi == nil ? 0.002 : 0.1))
            k += 1
        }
    }
    seg.flush(at: Double(k) * 0.012)
    return seg.notes
}

@Suite("Held notes")
struct HeldNoteTests {
    @Test(arguments: 1...5)
    func aShortGapDoesNotSplitANote(lost: Int) throws {
        let heard = notes([(48.5, 40), (nil, lost), (48.4, 40)])
        #expect(heard.count == 1)
        let note = try #require(heard.first)
        #expect(note.start == 0)
        #expect(close(note.end, Double(80 + lost) * 0.012))
        #expect(notes([(48.5, 40), (nil, lost), (48.4, 40)], maxGap: 0).count == 2) // the web app's rule
    }

    @Test func aLongerGapEndsTheNoteWhereItWasLost() {
        let heard = notes([(48, 40), (nil, 6), (48, 40)])
        #expect(heard.count == 2)
        #expect(close(heard.first?.end, 40 * 0.012))
        #expect(close(heard.last?.start, 46 * 0.012))
    }

    @Test func aNewPitchAfterAShortGapIsANewNote() {
        let heard = notes([(48, 40), (nil, 2), (50, 40)])
        #expect(heard.map { jsRound($0.midi) } == [48, 50])
        #expect(close(heard.first?.end, 40 * 0.012)) // where it was lost, not where the next one starts
        #expect(close(heard.last?.start, 42 * 0.012))
    }

    @Test func aBlipBeforeAGapIsNotPartOfTheNextNote() {
        let heard = notes([(60, 1), (nil, 2), (48, 40)])
        #expect(heard.count == 1)
        #expect(close(heard.first?.start, 3 * 0.012))
    }

    @Test func aTakeThatStopsInAGapEndsTheNoteWhereItWasLost() {
        #expect(close(notes([(48, 40), (nil, 3)]).first?.end, 40 * 0.012))
    }

    @Test func aJumpInTimeEndsTheNote() {
        // The input was switched mid-take: no frames at all for a while, then the same pitch.
        var seg = NoteSegmenter()
        for k in 0..<20 { _ = seg.push(PitchFrame(time: Double(k) * 0.012, hz: 220, level: 0.1)) }
        _ = seg.push(PitchFrame(time: 0.24, hz: nil, level: 0))
        let ended = seg.push(PitchFrame(time: 1, hz: 220, level: 0.1))
        #expect(close(ended?.end, 0.24))
        #expect(seg.current() == nil) // one frame so far
    }

    @Test func theNoteBeingSungIsStillTheSameOneAfterAGap() {
        var seg = NoteSegmenter()
        for k in 0..<30 { _ = seg.push(PitchFrame(time: Double(k) * 0.012, hz: k == 15 ? nil : 220, level: 0.1)) }
        #expect(seg.current()?.start == 0)
    }

    /// A real signal through the whole pipeline: a held voice that drops out for 40 ms twice.
    @Test func aHeldVoiceWithDropoutsIsOneNote() {
        let rate = 48000.0
        let voice = (0..<Int(rate * 2)).map { i -> Float in
            let t = Double(i) / rate
            if (0.7..<0.74).contains(t) || (1.3..<1.34).contains(t) { return 0 }
            return Float((1...4).reduce(0.0) { $0 + sin(2 * .pi * 134.6 * Double($1) * t) / Double($1) } * 0.05)
        }
        func count(maxGap: Double) -> Int {
            var tracker = PitchTracker(sampleRate: rate)
            var seg = NoteSegmenter(maxGap: maxGap)
            for f in tracker.push(voice) { _ = seg.push(f) }
            seg.flush(at: 2)
            return seg.notes.count
        }
        #expect(count(maxGap: 0) == 3)
        #expect(count(maxGap: 0.065) == 1)
    }

    @Test func aSavedTakeReadsBackTheSame() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "take-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let take = AudioFileSamples(samples: (0..<9000).map { Float(sin(Double($0) * 0.02)) * 0.3 }, sampleRate: 44100)
        try take.write(to: url)
        let back = try AudioFileSamples(contentsOf: url)
        #expect(back.sampleRate == 44100)
        #expect(back.samples == take.samples)
    }
}
