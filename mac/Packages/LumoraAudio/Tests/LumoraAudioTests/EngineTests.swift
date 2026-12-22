import LumoraCore
import Testing
@testable import LumoraAudio
import LumoraAudioDemoSong

@Suite("Engine timing")
@MainActor
struct EngineTimingTests {
    static let pluck = TrackSettings(id: "click", role: .arp, instrument: .pluck, volume: 1)

    /// A short note on every beat.
    static let beats: StepSource = { _, step in
        step % 4 == 0 ? [.note(NoteEvent(midis: [84], len: 0.5, velocity: 1))] : []
    }

    @Test("notes land on the sample they're scheduled for, with no drift")
    func sampleAccurate() throws {
        let engine = try offlineEngine([Self.pluck], bpm: 120, source: Self.beats)
        engine.play()
        let out = try engine.render(seconds: 8.2).channel(0)
        let onsets = Measure.onsets(out)
        #expect(onsets.count == 17)
        // At 120 bpm a beat is 0.5 s: exactly 24,000 samples, every time.
        for (a, b) in zip(onsets, onsets.dropFirst()) { #expect(b - a == 24_000) }
        // The first lands `startLead` (50 ms) after play, plus the master chain's look-ahead.
        let expected = 0.05 * 48_000 + engine.masterLatency * 48_000
        #expect(abs(Double(onsets[0]) - expected) < 48, "first onset \(onsets[0]) vs \(expected)")
    }

    @Test("odd tempos keep their fractional step lengths without drift")
    func fractionalTempo() throws {
        let engine = try offlineEngine([Self.pluck], bpm: 137, source: Self.beats)
        engine.play()
        let onsets = Measure.onsets(try engine.render(seconds: 10).channel(0))
        let beat = 60.0 / 137 * 48_000 // 21,021.9 samples
        for (i, t) in onsets.enumerated() {
            #expect(abs(Double(t - onsets[0]) - Double(i) * beat) <= 1, "beat \(i) drifted")
        }
    }

    @Test("a tempo change lands at the next unscheduled step and keeps time from there")
    func tempoChange() throws {
        let engine = try offlineEngine([Self.pluck], bpm: 120, source: Self.beats)
        engine.play()
        var out = try engine.render(seconds: 2.02).channel(0)
        let changedAt = 2.02 * 48_000
        engine.bpm = 150
        out += try engine.render(seconds: 4).channel(0)
        let onsets = Measure.onsets(out)
        let old = 24_000.0, new = 60.0 / 150 * 48_000 // 19,200
        let intervals = zip(onsets, onsets.dropFirst()).map { Double($1 - $0) }
        // Every gap is a whole beat of one tempo or, once, the step that straddles the change.
        let firstNew = try #require(onsets.firstIndex { Double($0) > changedAt + 0.1 * 48_000 + old / 4 })
        for (i, gap) in intervals.enumerated() where i + 1 < firstNew - 1 { #expect(abs(gap - old) <= 1) }
        for (i, gap) in intervals.enumerated() where i >= firstNew { #expect(abs(gap - new) <= 1) }
        // And no drift after the change.
        for (k, t) in onsets[firstNew...].enumerated() {
            #expect(abs(Double(t - onsets[firstNew]) - Double(k) * new) <= 1)
        }
    }

    @Test("the next bar line is bar-aligned and far enough ahead")
    func nextBar() throws {
        let engine = try offlineEngine([Self.pluck], bpm: 120, source: Self.beats)
        engine.play()
        _ = try engine.render(seconds: 1.3)
        let (time, bar) = engine.nextBar(minLead: 0.5)
        // Bars are 2 s at 120 bpm and start 50 ms after play: bar 1 at 2.05 s.
        #expect(bar == 1)
        #expect(abs(time - 2.05) < 0.0001)
        let (later, laterBar) = engine.nextBar(minLead: 1.0)
        #expect(laterBar == 2 && abs(later - 4.05) < 0.0001)
    }

    @Test("stop ends the loop; play starts again from bar 0")
    func stopAndReplay() throws {
        let engine = try offlineEngine([Self.pluck], bpm: 120, source: Self.beats)
        var steps: [Int] = []
        let token = engine.onNote { steps.append($0.absStep) }
        engine.play()
        _ = try engine.render(seconds: 1.1)
        engine.stop()
        let quiet = try engine.render(seconds: 2).channel(0)
        #expect(Measure.rms(quiet[48_000...]) < 0.0005)
        engine.play()
        _ = try engine.render(seconds: 0.6)
        #expect(steps == [0, 4, 8, 0, 4])
        token.cancel()
    }
}

@Suite("Engine mixing")
@MainActor
struct EngineMixTests {
    static let held: StepSource = { _, step in
        step % 16 == 0 ? [.note(NoteEvent(midis: [60, 64, 67], len: 16, velocity: 0.9))] : []
    }

    @Test("ducking dips the music about 10 dB over 0.15 s, from the time asked, and back")
    func ducking() throws {
        let engine = try offlineEngine([TrackSettings(id: "pad", role: .pad, instrument: .organ, volume: 0.9)], source: Self.held)
        engine.play()
        engine.duck(true, at: 1.0)
        engine.duck(false, at: 1.6) // a later plan replaces the earlier
        engine.duck(true, at: 1.0)
        let out = try engine.render(seconds: 1.8).channel(0)
        let before = Measure.rms(out[38_000..<47_000]), during = Measure.rms(out[60_000..<80_000])
        let drop = Measure.dB(during / before)
        #expect(drop < -8 && drop > -12, "ducked by \(drop) dB")
        engine.duck(false)
        let back = try engine.render(seconds: 0.6).channel(0)
        #expect(abs(Measure.dB(Measure.rms(back[12_000...]) / before)) < 1.5)
    }

    @Test("volume and mute: a muted track is silent and plays nothing to the feed")
    func volumeAndMute() throws {
        var track = TrackSettings(id: "pad", role: .pad, instrument: .organ, volume: 0.9)
        let engine = try offlineEngine([track], source: Self.held)
        var played = 0
        let token = engine.onNote { _ in played += 1 }
        engine.play()
        let loud = Measure.rms(try engine.render(seconds: 1).channel(0)[12_000...])
        track.volume = 0.45
        engine.setTracks([track])
        let soft = Measure.rms(try engine.render(seconds: 1).channel(0)[12_000...])
        // volume^1.6: half the volume is about -9.6 dB.
        #expect(abs(Measure.dB(soft / loud) + 9.6) < 1.5)
        track.muted = true
        engine.setTracks([track])
        // Anything already inside the look-ahead was scheduled before the mute.
        _ = try engine.render(seconds: 0.2)
        let count = played
        let muted = try engine.render(seconds: 2.5).channel(0)
        #expect(Measure.rms(muted[24_000...]) < 0.0005)
        #expect(played == count)
        token.cancel()
    }

    @Test("the played-note feed reports role, notes, velocity and audio-clock time")
    func feed() throws {
        let engine = try offlineEngine(DiscoLoop.tracks, bpm: DiscoLoop.bpm, source: DiscoLoop.source)
        var notes: [PlayedNote] = []
        let token = engine.onNote { notes.append($0) }
        engine.play()
        _ = try engine.render(seconds: engine.barSeconds())
        let bass = notes.filter { $0.trackID == "bass" }
        #expect(bass.count == 8)
        #expect(bass.first?.role == .bass && bass.first?.midis == [38] && bass.first?.velocity == 1)
        let step = 60 / DiscoLoop.bpm / 4
        for n in notes { #expect(abs(n.time - (0.05 + Double(n.absStep) * step)) < 0.0001) }
        #expect(Set(notes.map(\.role)) == [.chords, .bass, .drums, .arp])
        token.cancel()
    }

    @Test("adding, removing and changing a track's instrument while playing")
    func changes() throws {
        var tracks = [TrackSettings(id: "a", role: .chords, instrument: .organ, volume: 0.8)]
        let engine = try offlineEngine(tracks, source: Self.held)
        engine.play()
        _ = try engine.render(seconds: 0.5)
        tracks[0].instrument = .strings
        tracks.append(TrackSettings(id: "d", role: .drums, instrument: .kit909))
        engine.setTracks(tracks)
        let both = try engine.render(seconds: 2.2).channel(0)
        #expect(Measure.rms(both[..<96_000]) > 0.01)
        engine.setTracks([])
        _ = try engine.render(seconds: 3) // the old instrument's ring-out
        let empty = try engine.render(seconds: 0.5).channel(0)
        #expect(Measure.peak(empty[...]) < 0.002)
    }

    @Test("the disco loop renders, with every part audible")
    func discoLoop() throws {
        let engine = try offlineEngine(DiscoLoop.tracks, bpm: DiscoLoop.bpm, source: DiscoLoop.source)
        engine.play()
        let out = try engine.render(seconds: Double(DiscoLoop.bars) * engine.barSeconds())
        let mono = out.mono
        #expect(mono.allSatisfy { $0.isFinite })
        #expect(Measure.rms(mono[...]) > 0.05)
        #expect(Measure.peak(mono[...]) < 1.0)
    }
}
