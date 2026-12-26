// Turns a track and the song into the notes for one 16th-note step (src/song/patterns.ts). Pure and
// deterministic: the same step always gives the same notes, so the loop is stable but edits apply on the next
// step.

import Foundation

public let stepsPerBar = 16

public enum DrumHit: String, Codable, CaseIterable, Sendable, BitwiseCopyable {
    case kick, snare, clap, chh, ohh
    case tomLow = "tom_low"
    case tomMid = "tom_mid"
    case tomHigh = "tom_high"
    case perc
}

public struct NoteEvent: Equatable, Sendable {
    public var midis: [Int]
    public var len: Double // in 16th steps
    public var velocity: Double // 0-1
    public var offset: Double // in 16th steps, for swing and humanize (may be negative)
    public var index: Int? // position of the note in a recorded take

    public init(midis: [Int], len: Double, velocity: Double, offset: Double = 0, index: Int? = nil) {
        self.midis = midis
        self.len = len
        self.velocity = velocity
        self.offset = offset
        self.index = index
    }
}

public struct HitEvent: Equatable, Sendable {
    public var hit: DrumHit
    public var velocity: Double
    public var offset: Double

    public init(hit: DrumHit, velocity: Double, offset: Double = 0) {
        self.hit = hit
        self.velocity = velocity
        self.offset = offset
    }
}

/// What a track plays on one step: a note (or chord) or a drum hit. Encodes as the web app's
/// `{ kind: "note", ... }` / `{ kind: "hit", ... }`.
public enum StepEvent: Equatable, Sendable, Encodable {
    case note(NoteEvent)
    case hit(HitEvent)

    public var offset: Double {
        switch self {
        case .note(let n): n.offset
        case .hit(let h): h.offset
        }
    }

    public var velocity: Double {
        switch self {
        case .note(let n): n.velocity
        case .hit(let h): h.velocity
        }
    }

    enum CodingKeys: String, CodingKey { case kind, midis, len, velocity, offset, index, hit }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .note(let n):
            try c.encode("note", forKey: .kind)
            try c.encode(n.midis, forKey: .midis)
            try c.encode(n.len, forKey: .len)
            try c.encode(n.velocity, forKey: .velocity)
            try c.encode(n.offset, forKey: .offset)
            try c.encodeIfPresent(n.index, forKey: .index)
        case .hit(let h):
            try c.encode("hit", forKey: .kind)
            try c.encode(h.hit, forKey: .hit)
            try c.encode(h.velocity, forKey: .velocity)
            try c.encode(h.offset, forKey: .offset)
        }
    }
}

/// The chord under a step.
public struct ChordAtStep: Equatable, Sendable {
    public var slot: ChordSlot
    public var chord: Chord
    public var slotIndex: Int
    public var barInSlot: Int // 0-based bar within the chord's slot
    public var next: Chord
}

private let velocities: [UInt8: Double] = [UInt8(ascii: "x"): 1, UInt8(ascii: "o"): 0.7, UInt8(ascii: "g"): 0.25]

private func chordRhythm(_ pattern: Pattern) -> String {
    switch pattern {
    case .stabs: "x.....x...x....."
    case .offbeat: "..x...x...x...x."
    case .pulse: "x.o.x.o.x.o.x.o."
    case .syncopated: "x..x..x.....x..."
    case .houseStabs: "..x..x..x...x..x"
    // Sustained, and the fallback for patterns that aren't chord patterns. The others are listed, not
    // `default`, so a new pattern can't build until each table here says what it plays.
    case .sustained, .melody, .root, .discoOctaves, .live, .walking, .up, .down, .updown, .random, .fourOnFloor, .disco, .house, .liveGroove, .breakbeat, .halftime, .eighths, .sixteenths, .offbeats, .backbeat, .quarters: "x..............."
    }
}

private func bassRhythm(_ pattern: Pattern) -> String {
    switch pattern {
    case .discoOctaves: "x.o.x.o.x.o.x.o."
    case .live: "x..o..x.o.g.x.og"
    case .walking: "x...o...o...o..."
    case .syncopated: "x..o..x...o..x.."
    case .offbeat: "..x...x...x...x."
    // Root, and the fallback for patterns that aren't bass patterns.
    case .root, .sustained, .stabs, .pulse, .houseStabs, .melody, .up, .down, .updown, .random, .fourOnFloor, .disco, .house, .liveGroove, .breakbeat, .halftime, .eighths, .sixteenths, .offbeats, .backbeat, .quarters: "x...x...x...x..."
    }
}

/// One drum's line in a pattern: the hit, and the line's characters, one per 16th step.
private typealias DrumLine = (hit: DrumHit, steps: [UInt8])

/// A drum pattern's lines, ready to read step by step.
private func drumLines(_ pattern: Pattern) -> [DrumLine] {
    drumPattern(pattern).map { ($0, Array($1.utf8)) }
}

/// Each drum pattern's lines, in the order the web app lists them (the order hits come out in).
private func drumPattern(_ pattern: Pattern) -> [(DrumHit, String)] {
    switch pattern {
    case .disco: [(.kick, "x...x...x...x..."), (.snare, "....x.......x..."), (.ohh, "..x...x...x...x."), (.chh, "o..oo..oo..oo..o")]
    case .house: [(.kick, "x...x...x...x..."), (.clap, "....x.......x..."), (.ohh, "..x...x...x...x."), (.chh, "o..o.o.oo..o.o.o")]
    case .liveGroove: [(.kick, "x...x...x...x..."), (.snare, "....x..g.g..x..g"), (.chh, "xoooxoooxoooxooo"), (.ohh, "..............o.")]
    case .breakbeat: [(.kick, "x.x.......x....."), (.snare, "....x..g.g..x..."), (.chh, "x.o.x.o.x.o.x.o.")]
    case .halftime: [(.kick, "x.........x....."), (.snare, "........x......."), (.chh, "x.o.x.o.x.o.x.o.")]
    // Four on the floor, and the fallback for patterns that aren't drum patterns.
    case .fourOnFloor, .sustained, .stabs, .offbeat, .pulse, .syncopated, .houseStabs, .melody, .root, .discoOctaves, .live, .walking, .up, .down, .updown, .random, .eighths, .sixteenths, .offbeats, .backbeat, .quarters:
        [(.kick, "x...x...x...x..."), (.clap, "....x.......x..."), (.chh, "..o...o...o...o.")]
    }
}

/// Fill played on the last bar of the loop by the live drummer.
private let liveFill: [(DrumHit, String)] = [
    (.kick, "x...x...x......."), (.snare, "....x.......xxx."), (.tomHigh, "............x..."),
    (.tomMid, ".............x.."), (.tomLow, "..............xx"), (.chh, "xoooxoooxooo...."),
]

private let liveFillLines: [DrumLine] = liveFill.map { ($0, Array($1.utf8)) }

/// Where the fill's last beat starts (its snare and toms): the pickup into a section.
private let pickupStep = 12

private func percRhythm(_ pattern: Pattern) -> String {
    switch pattern {
    case .sixteenths: "xoooxoooxoooxooo"
    case .offbeats: "..x...x...x...x."
    case .backbeat: "....x.......x..."
    case .quarters: "x...x...x...x..."
    // Eighths, and the fallback for patterns that aren't percussion patterns.
    case .eighths, .sustained, .stabs, .offbeat, .pulse, .syncopated, .houseStabs, .melody, .root, .discoOctaves, .live, .walking, .up, .down, .updown, .random, .fourOnFloor, .disco, .house, .liveGroove, .breakbeat, .halftime: "x.o.x.o.x.o.x.o."
    }
}

private func rateSteps(_ rate: Rate) -> Double {
    switch rate {
    case .quarter: 4
    case .eighth: 2
    case .sixteenth: 1
    case .thirtySecond: 0.5
    }
}

/// A song worked out once for playback: its chord slots, every slot voiced and voice-led per register, each
/// take's middle note, and each of the song's tracks made ready to play (see `Part`). Build one per song (and
/// set of takes), then ask it for the events of each track at each step.
public struct Arrangement: Sendable {
    public let song: Song
    public let takes: [String: MelodyTake]
    public let loopBars: Int
    public let loopSteps: Int
    private let slots: [(slot: ChordSlot, chord: Chord, startBar: Int)]
    private let voicings: [Int: [[Int]]] // by register center, one voicing per slot, voice-led in order
    private let middleNotes: [String: Int] // by take id: the take's upper median note
    private let parts: [String: Part] // by track id: the song's tracks, made ready to play
    /// The song's sections laid out, when it has any: who plays at each step.
    public let timeline: Timeline?

    public init(song: Song, takes: [MelodyTake] = []) {
        self.song = song
        var byId: [String: MelodyTake] = [:]
        for take in takes { byId[take.id] = take } // a later take with the same id wins, as in a Map
        self.takes = byId
        timeline = Timeline(song)
        middleNotes = byId.compactMapValues(middleNote)
        loopBars = song.loopBars
        loopSteps = loopBars * stepsPerBar
        var startBar = 0
        var slots: [(slot: ChordSlot, chord: Chord, startBar: Int)] = []
        for slot in song.progression {
            guard let chord = parseChord(slot.chord) else { continue }
            slots.append((slot, chord, startBar))
            startBar += slot.bars
        }
        self.slots = slots
        var voicings: [Int: [[Int]]] = [:]
        for octave in 0...7 {
            let center = Self.center(octave: octave)
            voicings[center] = Self.voiceLead(slots.map(\.chord), center: center)
        }
        self.voicings = voicings
        var parts: [String: Part] = [:]
        for track in song.tracks { parts[track.id] = Part(track, takes: byId, middleNotes: middleNotes) }
        self.parts = parts
    }

    /// What a track needs worked out before it plays, done once per track instead of on every step, as the
    /// web app memoizes it: what it plays (below) and the salt that keeps two tracks' humanizing apart.
    private struct Part: Sendable {
        let track: Track
        let play: Play
        /// stringHash(track.id), so two tracks don't drift in lockstep.
        let salt: Int
        let dials: Dials
        /// Whether the rhythm has a note on a beat. One that has none (an off-beat skank) is never thinned:
        /// the simpler dial leaves the beats, and there would be nothing left.
        var onTheBeat: Bool {
            guard case .chords(let rhythm) = play else {
                guard case .bass(let rhythm) = play else { return true }
                return Self.strikesABeat(rhythm)
            }
            return Self.strikesABeat(rhythm)
        }

        private static func strikesABeat(_ rhythm: [RhythmStep]) -> Bool {
            rhythm.indices.contains { if $0 % 4 == 0, case .hit = rhythm[$0] { true } else { false } }
        }

        init(_ track: Track, takes: [String: MelodyTake], middleNotes: [String: Int]) {
            self.track = track
            dials = track.dials
            salt = stringHash(track.id)
            func rhythm(_ steps: String) -> [RhythmStep] { compileRhythm(Array(steps.utf8)) }
            if track.playsTake {
                // A take with no notes, or no bars (which never lines up with a step), plays nothing.
                guard let id = track.melodyId, let take = takes[id], let middle = middleNotes[id], take.bars != 0 else {
                    play = .silent
                    return
                }
                play = .take(take, shift: track.transpose + registerShift(track, middle: middle))
                return
            }
            play = switch track.role.family {
            case .harmony: .chords(rhythm(track.steps ?? chordRhythm(track.pattern)))
            case .bass: .bass(rhythm(track.steps ?? bassRhythm(track.pattern)))
            case .arp: .arp
            case .melody: .silent // lead and vocal always play a take (above)
            case .drums: .drums(drumLines(track.pattern), fills: track.pattern == .liveGroove)
            case .perc: .perc(Array((track.steps ?? percRhythm(track.pattern)).utf8))
            }
        }
    }

    /// What a part plays, decided once: its kind, with the rhythm or take that kind needs.
    private enum Play: Sendable {
        case take(MelodyTake, shift: Int) // the take, and the semitones it moves: transpose plus registerShift
        case chords([RhythmStep]) // the track's own steps, else its pattern's, compiled
        case bass([RhythmStep])
        case arp
        case drums([DrumLine], fills: Bool) // fills: the live drummer's fill on the loop's last bar
        case perc([UInt8]) // the rhythm's characters
        case silent
    }

    /// The track made ready to play: the one worked out up front when it's the song's own, else a new one.
    private func part(_ track: Track) -> Part {
        if let part = parts[track.id], part.track == track { return part }
        return Part(track, takes: takes, middleNotes: middleNotes)
    }

    private static func center(octave: Int) -> Int { 12 * (octave + 1) + 4 }

    private static func voiceLead(_ chords: [Chord], center: Int) -> [[Int]] {
        var previous: [Int]?
        return chords.map { chord in
            let voicing = voiceChord(chord, center: center, previous: previous)
            previous = voicing
            return voicing
        }
    }

    private func voicing(slotIndex: Int, center: Int) -> [Int] {
        let led = voicings[center] ?? Self.voiceLead(slots.map(\.chord), center: center)
        return slotIndex < led.count ? led[slotIndex] : []
    }

    /// The chord under a step, or nil with no chords.
    public func chord(at absStep: Int) -> ChordAtStep? {
        guard !slots.isEmpty else { return nil }
        let bar = mod(absStep, loopSteps) / stepsPerBar
        guard let i = slots.firstIndex(where: { bar < $0.startBar + $0.slot.bars }) else { return nil }
        let s = slots[i]
        return ChordAtStep(slot: s.slot, chord: s.chord, slotIndex: i, barInSlot: bar - s.startBar, next: slots[(i + 1) % slots.count].chord)
    }

    /// What a track plays at a step (steps since the transport started).
    public func events(for track: Track, at absStep: Int) -> [StepEvent] {
        if track.muted { return [] }
        let part = part(track)
        let step = mod(absStep, stepsPerBar)
        let place = timeline?.place(at: absStep)
        let sitsOut = place?.span.silent.contains(track.id) ?? false
        var fill = false
        if case .drums = part.play, let place, let next = place.leadsInto {
            // The way into the next section is a fill: the whole bar from a drummer who's playing a section
            // long enough for one, its last beat as a pickup from one who has been sitting out.
            let from = sitsOut || place.span.bars < 4 ? pickupStep : 0
            fill = step >= from && !(sitsOut && next.silent.contains(track.id))
        }
        if sitsOut, !fill { return [] }
        if case .drums(_, let live) = part.play, !sitsOut { fill = fill || ownFill(part, live: live, absStep, place) }
        let played = rawEvents(part, absStep, step, fill: fill)
        // A fill is played whole, whatever the dial.
        return (fill ? played : thinnedOrFilled(played, part, absStep, step)).map { feel($0, part, absStep, step) }
    }

    /// A drummer's own fills: the live drummer's on the loop's last bar, and the fills dial's on the last bar
    /// of every eight, four or two. Those are counted back from the end of the section (of the loop, in a song
    /// with no sections; over as many loops as it takes when the loop is shorter), so one always leads back to
    /// the top and they fall in the same bars every time round.
    private func ownFill(_ part: Part, live: Bool, _ absStep: Int, _ place: Timeline.Place?) -> Bool {
        let bar = mod(absStep, loopSteps) / stepsPerBar
        if live, loopBars >= 2, bar == loopBars - 1 { return true }
        let fills = part.dials.fills
        guard fills > 0, absStep >= 0 else { return false }
        let every = fills >= 0.75 ? 2 : fills >= 0.4 ? 4 : 8
        if let place { return (place.span.bars - 1 - place.barInSection) % every == 0 }
        let loopsPerFill = max(1, Int((Double(every) / Double(loopBars)).rounded()))
        return (loopBars - 1 - bar) % every == 0 && (absStep / loopSteps + 1) % loopsPerFill == 0
    }

    /// The busier/simpler dial, which never touches the beat itself. Simpler takes away what's played between
    /// the beats, the sixteenths over the first half of its turn and the off-beat eighths over the second;
    /// busier puts quiet notes into the gaps there. The same steps every time round the loop.
    private func thinnedOrFilled(_ played: [StepEvent], _ part: Part, _ absStep: Int, _ step: Int) -> [StepEvent] {
        let busy = part.dials.complexity
        guard busy != 0, step % 4 != 0 else { return played }
        let sixteenth = step % 2 == 1
        let chance = hash(mod(absStep, loopSteps), part.salt + 31)
        if busy < 0 {
            guard -busy > (sixteenth ? 0 : 0.5) + 0.5 * chance else { return played }
            return played.filter { !canGo($0, part, absStep) }
        }
        guard played.isEmpty, !isHeld(part, absStep), chance < busy * (sixteenth ? 0.6 : 0.3) else { return played }
        return ghost(part, absStep, step)
    }

    /// What the simpler dial may take: a drummer's hats and percussion (never the kick, snare or clap, which
    /// are the beat wherever they fall), an arp's notes, a rhythm's short notes. Never a note the rhythm holds,
    /// a sung line, or anything from a rhythm with no note on a beat.
    private func canGo(_ event: StepEvent, _ part: Part, _ absStep: Int) -> Bool {
        switch part.play {
        case .take, .silent: return false
        case .perc, .arp: return true
        case .drums:
            guard case .hit(let hit) = event else { return false }
            return ![DrumHit.kick, .snare, .clap].contains(hit.hit)
        case .chords, .bass: return part.onTheBeat && !isHeld(part, absStep)
        }
    }

    /// Whether the part's rhythm holds a note over this step, or strikes one here that it then holds.
    private func isHeld(_ part: Part, _ absStep: Int) -> Bool {
        let rhythm: [RhythmStep]
        switch part.play {
        case .chords(let steps), .bass(let steps): rhythm = steps
        case .take, .arp, .drums, .perc, .silent: return false
        }
        guard !rhythm.isEmpty else { return false }
        switch rhythm[mod(absStep, rhythm.count)] {
        case .rest: return false
        case .hit(let hit): return hit.ring != nil
        case .hold: return true
        }
    }

    /// A quiet extra note for a busier part: the chord or its root again, a brushed hat or snare.
    private func ghost(_ part: Part, _ absStep: Int, _ step: Int) -> [StepEvent] {
        let quiet = 0.3
        let track = part.track
        switch part.play {
        case .chords:
            // Not over a chord that's being held.
            guard track.pattern != .sustained || !(track.steps ?? "").isEmpty, let at = chord(at: absStep) else { return [] }
            return [.note(NoteEvent(midis: voicing(slotIndex: at.slotIndex, center: center(track)), len: 1, velocity: quiet, offset: 0))]
        case .bass:
            guard let at = chord(at: absStep) else { return [] }
            return [.note(NoteEvent(midis: [bassRoot(at.chord.bass, octave: track.octave)], len: 1, velocity: quiet, offset: 0))]
        case .drums: return [.hit(HitEvent(hit: step % 2 == 0 ? .snare : .chh, velocity: quiet * 0.8, offset: 0))]
        case .perc: return [.hit(HitEvent(hit: .perc, velocity: quiet, offset: 0))]
        case .arp, .take, .silent: return []
        }
    }

    private func rawEvents(_ part: Part, _ absStep: Int, _ step: Int, fill: Bool) -> [StepEvent] {
        switch part.play {
        case .take(let take, let shift): melodyEvents(take, shift, absStep)
        case .chords(let rhythm): chordEvents(part.track, rhythm, absStep, step)
        case .bass(let rhythm): bassEvents(part.track, rhythm, absStep, step)
        case .arp: arpEvents(part.track, absStep, step)
        case .drums(let lines, _): drumEvents(lines, fill: fill, step)
        case .perc(let rhythm): percEvents(rhythm, absStep)
        case .silent: []
        }
    }

    private func chordEvents(_ track: Track, _ rhythm: [RhythmStep], _ absStep: Int, _ step: Int) -> [StepEvent] {
        guard let at = chord(at: absStep) else { return [] }
        guard let note = strike(rhythm, absStep, at, step) else { return [] }
        let voiced = voicing(slotIndex: at.slotIndex, center: center(track))
        let sustained = (track.steps ?? "").isEmpty && track.pattern == .sustained
        // A sustained chord rings for its whole slot, except on a pad, which re-swells every bar.
        if sustained, at.barInSlot > 0, track.role != .pad { return [] }
        let len = sustained ? Double(toChordChange(at, step)) : note.held.map(Double.init) ?? Double(min(note.hit.gap, track.pattern == .pulse ? 1 : 3))
        return [.note(NoteEvent(midis: voiced, len: len, velocity: note.hit.velocity, offset: 0))]
    }

    private func bassEvents(_ track: Track, _ rhythm: [RhythmStep], _ absStep: Int, _ step: Int) -> [StepEvent] {
        guard let at = chord(at: absStep) else { return [] }
        guard let note = strike(rhythm, absStep, at, step) else { return [] }
        let hit = note.hit
        let root = bassRoot(at.chord.bass, octave: track.octave)
        let lastBarOfSlot = at.barInSlot == at.slot.bars - 1
        let intervals = at.chord.intervals
        var midi = root
        var len = Double(min(hit.gap, 3))
        let third = root + (intervals.count > 1 ? intervals[1] : 4)
        let fifth = root + (intervals.contains(7) ? 7 : intervals.count > 2 ? intervals[2] : 7)
        let nextRoot = bassRoot(at.next.bass, octave: track.octave)
        let approach = nextRoot - 1 >= root - 5 ? nextRoot - 1 : nextRoot + 1

        switch track.pattern {
        case .discoOctaves:
            midi = hit.index % 2 == 1 ? root + 12 : root
            len = 1
        case .walking:
            midi = [root, third, fifth, lastBarOfSlot ? approach : fifth][step / 4]
            len = 3
        case .syncopated:
            midi = hit.index % 2 == 1 ? fifth : root
        case .live:
            let choices = [root, root, fifth, root + 12, root + (intervals.count > 3 ? intervals[3] : 12), root]
            let r = hash(absStep % (stepsPerBar * 2), 7)
            midi = step == 0 ? root : choices[Int((r * Double(choices.count)).rounded(.down))]
            if lastBarOfSlot, step >= 14 { midi = approach }
            if hit.ghost { len = 0.5 }
        default:
            break
        }
        // A note the rhythm holds ("x---") rings for its hold, whatever length the pattern gives its notes.
        return [.note(NoteEvent(midis: [midi], len: note.held.map(Double.init) ?? len, velocity: hit.velocity, offset: 0))]
    }

    private func arpEvents(_ track: Track, _ absStep: Int, _ step: Int) -> [StepEvent] {
        guard let at = chord(at: absStep) else { return [] }
        let per = rateSteps(track.rate)
        let loopStep = mod(absStep, loopSteps)
        if per > 1, Double(step).truncatingRemainder(dividingBy: per) != 0 { return [] }
        let base = voicing(slotIndex: at.slotIndex, center: center(track))
        let pool = (base + base.map { $0 + 12 }).sorted()
        let notesThisStep = per < 1 ? Int(JS.round(1 / per)) : 1
        return (0..<notesThisStep).map { k in
            let n = Int((Double(loopStep) / max(per, 1)).rounded(.down)) * notesThisStep + k
            return .note(NoteEvent(
                midis: [pool[arpIndex(track.pattern, n, pool.count, seed: absStep + k)]],
                len: max(per, 0.5) * 0.9,
                velocity: n % 4 == 0 ? 0.9 : 0.65,
                offset: Double(k) * per
            ))
        }
    }

    private func arpIndex(_ pattern: Pattern, _ n: Int, _ size: Int, seed: Int) -> Int {
        switch pattern {
        case .down:
            return size - 1 - n % size
        case .updown:
            let cycle = max(1, size * 2 - 2)
            let i = n % cycle
            return i < size ? i : cycle - i
        case .random:
            return Int((hash(seed, 3) * Double(size)).rounded(.down))
        case .up, .sustained, .stabs, .offbeat, .pulse, .syncopated, .houseStabs, .melody, .root, .discoOctaves, .live, .walking, .fourOnFloor, .disco, .house, .liveGroove, .breakbeat, .halftime, .eighths, .sixteenths, .offbeats, .backbeat, .quarters:
            return n % size // up, and the fallback
        }
    }

    private func melodyEvents(_ take: MelodyTake, _ shift: Int, _ absStep: Int) -> [StepEvent] {
        let loop = take.bars * stepsPerBar
        let pos = mod(absStep - take.startBar * stepsPerBar, loop)
        return take.notes.enumerated().compactMap { index, n in
            n.step == pos ? .note(NoteEvent(midis: [n.midi + shift], len: Double(n.len), velocity: n.velocity, offset: 0, index: index)) : nil
        }
    }

    private func drumEvents(_ lines: [DrumLine], fill: Bool, _ step: Int) -> [StepEvent] {
        var out: [HitEvent] = []
        for (hit, line) in fill ? liveFillLines : lines {
            let ch = line[step]
            if isHit(ch) { out.append(HitEvent(hit: hit, velocity: velocities[ch] ?? 0.7, offset: 0)) }
        }
        // An open hat chokes the closed hat on the same step.
        if out.contains(where: { $0.hit == .ohh }) { out.removeAll { $0.hit == .chh } }
        return out.map(StepEvent.hit)
    }

    private func percEvents(_ rhythm: [UInt8], _ absStep: Int) -> [StepEvent] {
        guard !rhythm.isEmpty else { return [] }
        let ch = rhythm[mod(absStep, rhythm.count)]
        return isHit(ch) ? [.hit(HitEvent(hit: .perc, velocity: velocities[ch] ?? 0.7, offset: 0))] : []
    }

    /// How far the feel dial moves a part off the beat at full turn, in steps: about 25 ms at 120 bpm.
    static let feelSteps = 0.2
    /// How much harder, or gentler, the intensity dial plays at full turn.
    static let intensityGain = 0.4

    /// Swing pushes the off 16ths late; humanize
    /// nudges timing and velocity by a fixed pseudo-random amount; the feel dial sits the part behind or ahead
    /// of the beat, and the intensity dial plays it harder or gentler.
    private func feel(_ e: StepEvent, _ part: Part, _ absStep: Int, _ step: Int) -> StepEvent {
        var offset = e.offset + part.dials.feel * Self.feelSteps
        if step % 2 == 1 { offset += part.track.swing * 0.33 }
        let h = part.track.humanize
        let salt = part.salt
        if h > 0 { offset += (hash(absStep, salt + 11) - 0.5) * h * 0.3 }
        let played = e.velocity * (1 + part.dials.intensity * Self.intensityGain)
        let velocity = min(1, max(0, played * (1 - h * 0.35 * hash(absStep, salt + 23))))
        switch e {
        case .note(var n):
            n.offset = offset
            n.velocity = velocity
            return .note(n)
        case .hit(var x):
            x.offset = offset
            x.velocity = velocity
            return .hit(x)
        }
    }

    private func center(_ track: Track) -> Int { Self.center(octave: track.octave) }
}

/// What a track plays at a step. Builds an Arrangement for the one question; for playback keep one.
public func eventsAt(_ track: Track, song: Song, absStep: Int, takes: [MelodyTake] = []) -> [StepEvent] {
    Arrangement(song: song, takes: takes).events(for: track, at: absStep)
}

/// The chord under a step, or nil with no chords.
public func chordAt(_ song: Song, absStep: Int) -> ChordAtStep? {
    Arrangement(song: song).chord(at: absStep)
}

/// Whole octaves that move a sung line into the part's register: a bassline hummed at voice pitch plays an
/// octave or two down on the bass, a line for the arp goes up. Lead and vocal play it where it was sung.
public func registerShift(_ track: Track, _ take: MelodyTake) -> Int {
    middleNote(take).map { registerShift(track, middle: $0) } ?? 0
}

/// registerShift for a take whose middle note is known.
private func registerShift(_ track: Track, middle: Int) -> Int {
    if track.role.family == .melody { return 0 }
    let center = 12 * (track.octave + 1) + 4
    return 12 * Int(JS.round(Double(center - middle) / 12))
}

/// A take's middle note (upper median), or nil when it has no notes.
private func middleNote(_ take: MelodyTake) -> Int? {
    let sorted = take.notes.map(\.midi).sorted()
    return sorted.isEmpty ? nil : sorted[sorted.count / 2]
}

private func bassRoot(_ pc: Int, octave: Int) -> Int {
    let midi = 12 * (octave + 1) + pc
    return midi > 12 * (octave + 1) + 7 ? midi - 12 : midi
}

/// x, o and g start a note; "." is a rest and "-" holds the note before it.
private func isHit(_ ch: UInt8) -> Bool { ch == UInt8(ascii: "x") || ch == UInt8(ascii: "o") || ch == UInt8(ascii: "g") }

/// A note in a rhythm. ring: steps it lasts with the "-" after it, nil when none follow (the part's pattern
/// decides). gap: steps to the next note, wrapping round the rhythm. index: notes before it.
private struct RhythmHit {
    var velocity: Double
    var ghost: Bool
    var index: Int
    var ring: Int?
    var gap: Int
}

/// One step of a rhythm: a rest, a note, or a "-" still ringing the note before it, with the steps of it left.
private enum RhythmStep {
    case rest
    case hit(RhythmHit)
    case hold(RhythmHit, left: Int)
}

private func compileRhythm(_ rhythm: [UInt8]) -> [RhythmStep] {
    let n = rhythm.count
    var steps: [RhythmStep] = []
    var index = 0
    var current: (hit: RhythmHit, at: Int)?
    for i in 0..<n {
        let ch = rhythm[i]
        if isHit(ch) {
            var ring = 1
            while i + ring < n, rhythm[i + ring] == UInt8(ascii: "-") { ring += 1 }
            var gap = 1
            while gap < n, !isHit(rhythm[(i + gap) % n]) { gap += 1 }
            let hit = RhythmHit(velocity: velocities[ch] ?? 0.7, ghost: ch == UInt8(ascii: "g"), index: index, ring: ring > 1 ? ring : nil, gap: gap)
            index += 1
            current = (hit, i)
            steps.append(.hit(hit))
        } else if ch == UInt8(ascii: "-"), let held = current, let ring = held.hit.ring, ring != 0 {
            steps.append(.hold(held.hit, left: ring - (i - held.at)))
        } else {
            current = nil
            steps.append(.rest)
        }
    }
    return steps
}

/// Steps from here to the next chord change.
private func toChordChange(_ at: ChordAtStep, _ step: Int) -> Int {
    (at.slot.bars - at.barInSlot) * stepsPerBar - step
}

/// The note a pitched part's rhythm plays at this step, or nil. A held note stops at a chord change, and a hold
/// that runs on into the new chord strikes it, so the change is heard. held is how long the rhythm holds it, nil
/// when the part's pattern decides.
private func strike(_ compiled: [RhythmStep], _ absStep: Int, _ at: ChordAtStep, _ step: Int) -> (hit: RhythmHit, held: Int?)? {
    guard !compiled.isEmpty else { return nil }
    switch compiled[mod(absStep, compiled.count)] {
    case .rest:
        return nil
    case .hit(let hit):
        return (hit, hit.ring.map { min($0, toChordChange(at, step)) })
    case .hold(let hit, let left):
        guard at.barInSlot == 0, step == 0 else { return nil }
        return (hit, min(left, toChordChange(at, step)))
    }
}

/// Deterministic 0-1 value for a step, so "random" parts repeat identically every loop.
public func hash(_ n: Int, _ salt: Int) -> Double {
    let x = JSMath.sin(Double(n) * 12.9898 + Double(salt) * 78.233) * 43758.5453
    return x - x.rounded(.down)
}

private func stringHash(_ s: String) -> Int {
    var h = 0
    for unit in s.utf16 { h = (h * 31 + Int(unit)) % 997 }
    return h
}
