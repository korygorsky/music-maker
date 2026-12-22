// Which instruments play recordings, where those come from, and how each library's files become a
// SampleBank. The sources and levels are samples.ts's; the URL layouts are smplr 1.3's.
import LumoraCore
import Foundation
import os

/// How a soundfont holds a note past the end of its sample (each is about 3 seconds):
/// - published: loop points from the public soundfont loop data, looped for as long as the note lasts;
/// - ours: loop points the web app made (scripts/soundfont-loops.py), bundled here;
/// - decays: no loop, the sound dies away by itself the way a plucked or struck one does.
enum Sustain: Sendable, Hashable { case published, ours, decays }

/// A sample library to load.
enum SampleSource: Sendable, Hashable {
    /// A General MIDI instrument from the MusyngKite soundfont.
    case soundfont(String, Sustain)
    /// The Splendid Grand Piano, keys 36-96 (the register the parts use), five velocity layers.
    case grandPiano
    /// Greg Sullivan's Wurlitzer EP200.
    case wurlitzer
    /// A drum machine from the Drum Abuse packs.
    case drumMachine(String)

    var name: String {
        switch self {
        case .soundfont(let n, _): "soundfont \(n)"
        case .grandPiano: "grand piano"
        case .wurlitzer: "Wurlitzer"
        case .drumMachine(let m): "drum machine \(m)"
        }
    }
}

/// The machine's sample group for a drum hit, and its detune in cents (more for accents, over 0.85).
struct DrumSound: Sendable {
    var group: String
    var detune = 0.0
    var accentDetune = 0.0
}

/// Which sound a drum hit plays; nil: no sample, the synth plays it.
typealias DrumMap = @Sendable (DrumHit) -> DrumSound?

/// An instrument's recordings: where from, how loud, and for drums which sound each hit plays.
struct SampledPart: Sendable {
    var source: SampleSource
    /// Gain into the channel, set so a note peaks about as loud as the synth patch it replaces (samples.ts).
    var level: Double
    var drums: DrumMap?
}

private func kit(_ machine: String, _ level: Double) -> SampledPart {
    SampledPart(source: .drumMachine(machine), level: level) { hit in
        switch hit {
        case .kick: DrumSound(group: "Kick")
        case .snare: DrumSound(group: "Snare")
        case .clap: DrumSound(group: "Clap")
        case .chh: DrumSound(group: "Hi-Hat Closed")
        case .ohh: DrumSound(group: "Hi-Hat Open")
        case .tomLow: DrumSound(group: "Tom", detune: -500, accentDetune: -500)
        case .tomMid: DrumSound(group: "Tom")
        case .tomHigh: DrumSound(group: "Tom", detune: 400, accentDetune: 400)
        case .perc: nil
        }
    }
}

/// One percussion sound for every hit; accents can be pitched up (a higher conga).
private func one(_ machine: String, _ group: String, _ level: Double, accentDetune: Double = 0) -> SampledPart {
    SampledPart(source: .drumMachine(machine), level: level) { _ in DrumSound(group: group, accentDetune: accentDetune) }
}

/// Instruments that sound better recorded. Synth sounds (pads, synth and acid basses, saw leads, the
/// sparkle arp) stay synthesized, as they are on records; the vocals stay formant voices, because samples
/// can't sing your words.
func sampledPart(_ instrument: Instrument) -> SampledPart? {
    switch instrument {
    case .housePiano: SampledPart(source: .grandPiano, level: 0.47)
    case .electricPiano: SampledPart(source: .wurlitzer, level: 0.46)
    case .organ: SampledPart(source: .soundfont("drawbar_organ", .published), level: 2.4)
    case .strings: SampledPart(source: .soundfont("string_ensemble_1", .ours), level: 0.4)
    case .brass: SampledPart(source: .soundfont("brass_section", .published), level: 2.1)
    case .bell: SampledPart(source: .soundfont("celesta", .decays), level: 0.93)
    case .liveBass: SampledPart(source: .soundfont("electric_bass_finger", .decays), level: 1.5)
    case .slapBass: SampledPart(source: .soundfont("slap_bass_1", .decays), level: 3.5)
    case .flute: SampledPart(source: .soundfont("flute", .published), level: 4)
    case .whistle: SampledPart(source: .soundfont("whistle", .published), level: 4)

    case .kit909: kit("roland-tr-909", 1.0)
    case .kit808: kit("roland-tr-808", 1.3)
    case .kitLive: kit("linn-lm-2", 0.75) // LinnDrum: recorded acoustic drums
    case .kitDisco: kit("linn-lm-1", 0.9)

    case .tambourine: one("linn-lm-2", "Tambourine", 0.9)
    case .shaker: one("linn-lm-2", "Cabasa", 0.55)
    case .cowbell: one("linn-lm-2", "Cowbell", 0.28)
    case .conga: one("linn-lm-2", "Conga", 1.4, accentDetune: 500)
    case .clap: one("linn-lm-2", "Clap", 0.32)
    case .rimshot: one("roland-tr-909", "Rim", 0.57)
    case .openHat: one("linn-lm-2", "Hi-Hat Open", 0.75)

    default: nil
    }
}

/// smplr's gain chain in front of every sampler: the channel's default volume (MIDI 100, squared) and,
/// for soundfonts, their extra gain of 5.
func channelGain(_ source: SampleSource) -> Double {
    let volume = 100.0 * 100.0 / 16129.0
    if case .soundfont = source { return volume * 5 }
    return volume
}

/// Loads sample banks once each, from the disk cache or the network.
public actor SampleLibrary {
    public let cache: SampleCache
    private var banks: [SampleSource: Task<SampleBank, Error>] = [:]

    public init(cache: SampleCache = SampleCache()) {
        self.cache = cache
    }

    /// Whether this instrument plays recordings (and so needs loading).
    public nonisolated func hasSamples(_ instrument: Instrument) -> Bool { sampledPart(instrument) != nil }

    /// Downloads (once) and decodes everything this instrument plays. Throws if it can't.
    public func preload(_ instrument: Instrument) async throws {
        if let part = sampledPart(instrument) { _ = try await bank(part.source) }
    }

    func bank(_ source: SampleSource) async throws -> SampleBank {
        if let task = banks[source] { return try await task.value }
        let cache = self.cache
        let task = Task.detached(priority: .userInitiated) { try await SampleLibrary.load(source, cache: cache) }
        banks[source] = task
        do {
            return try await task.value
        } catch {
            banks[source] = nil // try again next time
            throw error
        }
    }

    static func load(_ source: SampleSource, cache: SampleCache) async throws -> SampleBank {
        switch source {
        case .soundfont(let name, let sustain): try await loadSoundfont(name, sustain, cache: cache)
        case .grandPiano: try await loadGrandPiano(cache: cache)
        case .wurlitzer: try await loadWurlitzer(cache: cache)
        case .drumMachine(let machine): try await loadDrumMachine(machine, cache: cache)
        }
    }

    // MARK: Soundfonts (MIDI.js)

    static func loadSoundfont(_ name: String, _ sustain: Sustain, cache: SampleCache) async throws -> SampleBank {
        let url = URL(string: "https://gleitz.github.io/midi-js-soundfonts/MusyngKite/\(name)-mp3.js")!
        let js = String(decoding: try await cache.data(for: url), as: UTF8.self)
        let loops: [String: [Double]]? = switch sustain {
        case .published:
            try? JSONDecoder().decode([String: [Double]].self, from: await cache.data(
                for: URL(string: "https://goldst.dev/midi-js-soundfonts/MusyngKite/\(name)-loop.json")!))
        case .ours:
            Bundle.module.url(forResource: "\(name)-loop", withExtension: "json")
                .flatMap { try? Data(contentsOf: $0) }
                .flatMap { try? JSONDecoder().decode([String: [Double]].self, from: $0) }
        case .decays: nil
        }

        // Each note is a base64 MP3 in the script; take them out once into files AVAudioFile can read.
        let folder = cache.derivedDirectory(for: url)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pattern = /"([A-G]b?[0-9])"\s*:\s*"data:audio\/(?:mpeg|mp3);base64,([^"]+)"/
        var notes: [(midi: Int, file: URL, name: String)] = []
        for match in js.matches(of: pattern) {
            let (_, noteName, b64) = match.output
            guard let midi = Pitch.midi(named: String(noteName)) else { continue }
            let file = folder.appending(path: "\(noteName).mp3")
            if !FileManager.default.fileExists(atPath: file.path) {
                guard let data = Data(base64Encoded: String(b64)) else { continue }
                try data.write(to: file, options: .atomic)
            }
            notes.append((midi, file, String(noteName)))
        }
        guard !notes.isEmpty else { throw SampleError.empty("soundfont \(name)") }

        var samples: [SampleData] = []
        var byRoot: [Int: (index: Int, name: String)] = [:]
        for note in notes {
            guard let data = try? SampleData(file: note.file) else { continue }
            byRoot[note.midi] = (samples.count, note.name)
            samples.append(data)
        }
        let regions = spreadKeyRanges(Array(byRoot.keys)).map { root, keys in
            let (index, noteName) = byRoot[root]!
            var region = SampleRegion(sample: index, keys: keys, pitch: Double(root))
            // Loop points are in frames at 44.1 kHz, as smplr reads them.
            if let loop = loops?[noteName], loop.count == 2, loop[1] > loop[0] {
                let scale = samples[index].sampleRate / 44_100
                region.loop = (loop[0] * scale, min(loop[1] * scale, Double(samples[index].frames - 2)))
            }
            return region
        }
        return SampleBank(samples: samples, regions: regions)
    }

    // MARK: Splendid Grand Piano

    private struct PianoLayer: Decodable {
        var name: String
        var velRange: [Int]
        var cutoff: Double?
        var samples: [[Sample]]
        enum Sample: Decodable {
            case midi(Int), name(String)
            init(from decoder: Decoder) throws {
                let c = try decoder.singleValueContainer()
                if let i = try? c.decode(Int.self) { self = .midi(i) } else { self = .name(try c.decode(String.self)) }
            }
        }
    }

    static func loadGrandPiano(cache: SampleCache) async throws -> SampleBank {
        guard let manifest = Bundle.module.url(forResource: "splendid-grand-piano", withExtension: "json") else {
            throw SampleError.empty("grand piano manifest")
        }
        let layers = try JSONDecoder().decode([PianoLayer].self, from: Data(contentsOf: manifest))
        let base = "https://smpldsnds.github.io/sfzinstruments-splendid-grand-piano/samples/"
        var samples: [SampleData] = []
        var regions: [SampleRegion] = []
        for layer in layers {
            var roots: [Int: String] = [:]
            for pair in layer.samples {
                guard pair.count == 2, case .midi(let midi) = pair[0], case .name(let name) = pair[1],
                      (36...96).contains(midi) else { continue }
                roots[midi] = name
            }
            let loaded = await withTaskGroup(of: (Int, SampleData?).self) { group in
                for (midi, name) in roots {
                    group.addTask { (midi, await decodeFirst(base, name, cache: cache)) }
                }
                var out: [Int: SampleData] = [:]
                for await (midi, data) in group { if let data { out[midi] = data } }
                return out
            }
            let velocities = layer.velRange[0]...layer.velRange[1]
            for (root, keys) in spreadKeyRanges(Array(loaded.keys)) {
                regions.append(SampleRegion(sample: samples.count, keys: keys, velocities: velocities, pitch: Double(root),
                                            lowpass: layer.cutoff, release: 0.5))
                samples.append(loaded[root]!)
            }
        }
        guard !regions.isEmpty else { throw SampleError.empty("grand piano") }
        return SampleBank(samples: samples, regions: regions)
    }

    // MARK: Wurlitzer (SFZ)

    static func loadWurlitzer(cache: SampleCache) async throws -> SampleBank {
        let base = "https://smpldsnds.github.io/sfzinstruments-greg-sullivan-e-pianos/wurlitzer-ep200/"
        let sfzURL = URL(string: base + "Wurlitzer%20EP200.sfz")!
        let sfz = String(decoding: try await cache.data(for: sfzURL), as: UTF8.self)
        let parsed = parseSFZ(sfz)
        let names = Set(parsed.map(\.sample))
        let files = await withTaskGroup(of: (String, SampleData?).self) { group in
            for name in names {
                // smplr's path rule for these libraries: "samples/<name without extension>".
                let stem = (name as NSString).deletingPathExtension
                group.addTask { (name, await decodeFirst(base + "samples/", stem, cache: cache)) }
            }
            var out: [String: SampleData] = [:]
            for await (name, data) in group { if let data { out[name] = data } }
            return out
        }
        var samples: [SampleData] = []
        var index: [String: Int] = [:]
        for name in names.sorted() {
            guard let data = files[name] else { continue }
            index[name] = samples.count
            samples.append(data)
        }
        // A region whose recording didn't decode is left out; the nearest one plays its keys.
        let regions = parsed.compactMap { r in
            index[r.sample].map {
                SampleRegion(sample: $0, keys: r.keys, velocities: r.velocities, pitch: r.pitch,
                             tuneCents: r.tune, volumeDb: r.volume, velocityTracks: r.velocityTracks)
            }
        }
        guard !regions.isEmpty else { throw SampleError.empty("Wurlitzer") }
        return SampleBank(samples: samples, regions: regions)
    }

    /// smplr takes the first format the browser can play from ["ogg", "m4a"]; Chrome plays Ogg, and so
    /// does Core Audio. Some of the libraries' .m4a files don't open at all, so Ogg first here too, then
    /// .m4a. nil when neither downloads and decodes.
    static func decodeFirst(_ base: String, _ stem: String, cache: SampleCache) async -> SampleData? {
        let encoded = stem.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? stem
        for ext in ["ogg", "m4a"] {
            guard let url = URL(string: base + encoded + "." + ext) else { continue }
            do {
                return try SampleData(file: try await cache.file(for: url))
            } catch {
                Logger.audio.info("\(url.lastPathComponent): \(String(describing: error))")
            }
        }
        return nil
    }

    // MARK: Drum machines (Drum Abuse)

    private struct Machine: Decodable {
        struct Set: Decodable {
            var url_path: String
            var samples: [String]
            var sample_instruments: [String]
        }
        var sample_sets: [Set]
    }

    /// The Drum Abuse pack each machine is in (smplr's MACHINES_BY_PACK, for the machines Lumora uses).
    static let machinePacks = ["linn-lm-1": "vol2", "roland-tr-808": "vol2", "linn-lm-2": "vol3", "roland-tr-909": "vol3"]

    /// encodeURIComponent on each path segment, as smplr builds Drum Abuse URLs.
    @Sendable static func encode(_ path: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~!*'()"))
        return path.split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: allowed)! }.joined(separator: "/")
    }

    /// Each group plays its first sample, as smplr's group alias does. Only those are downloaded.
    static func loadDrumMachine(_ machine: String, cache: SampleCache) async throws -> SampleBank {
        guard let pack = machinePacks[machine] else { throw SampleError.empty("unknown drum machine \(machine)") }
        let packBase = "https://smpldsnds.github.io/drum-abuse-\(pack)"
        let json = try await cache.data(for: URL(string: "\(packBase)/machines/\(machine).json")!)
        guard let set = try JSONDecoder().decode(Machine.self, from: json).sample_sets.first else {
            throw SampleError.empty(machine)
        }
        var firstOfGroup: [(group: String, file: String)] = []
        for (i, file) in set.samples.enumerated() where i < set.sample_instruments.count {
            let group = set.sample_instruments[i]
            if !group.isEmpty && !firstOfGroup.contains(where: { $0.group == group }) { firstOfGroup.append((group, file)) }
        }
        let loaded = try await withThrowingTaskGroup(of: (String, SampleData).self) { group in
            for (name, file) in firstOfGroup {
                group.addTask {
                    let url = URL(string: "\(packBase)/samples/\(Self.encode(set.url_path))/\(Self.encode(file))")!
                    return (name, try SampleData(file: try await cache.file(for: url)))
                }
            }
            var out: [String: SampleData] = [:]
            for try await (name, data) in group { out[name] = data }
            return out
        }
        var samples: [SampleData] = []
        var regions: [SampleRegion] = []
        var groups: [String: Int] = [:]
        for (name, _) in firstOfGroup {
            guard let data = loaded[name] else { continue }
            groups[name] = regions.count
            // Drum machines have one velocity layer: velocity only sets the level. They play to the end.
            regions.append(SampleRegion(sample: samples.count, keys: 0...127, pitch: 60, release: 0.3))
            samples.append(data)
        }
        guard !regions.isEmpty else { throw SampleError.empty(machine) }
        return SampleBank(samples: samples, regions: regions, groups: groups)
    }
}

/// One `<region>` of an SFZ file, with what its `<group>` and `<global>` set.
struct SFZRegion {
    var sample: String
    var keys: ClosedRange<Int>
    var velocities: ClosedRange<Int>
    var pitch: Double
    var tune: Double
    var volume: Double
    var velocityTracks: Bool
}

/// Reads the SFZ opcodes smplr reads: keys, velocities, pitch centre, tune, volume, `amp_veltrack` and
/// `#define`s. Everything else is left to defaults.
func parseSFZ(_ text: String) -> [SFZRegion] {
    var defines: [String: String] = [:]
    var lines: [String] = []
    for raw in text.split(whereSeparator: \.isNewline) {
        var line = String(raw)
        if let comment = line.range(of: "//") { line = String(line[..<comment.lowerBound]) }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("#define") {
            let parts = trimmed.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count >= 3 { defines[String(parts[1])] = String(parts[2]) }
            continue
        }
        lines.append(trimmed)
    }
    var body = lines.joined(separator: " ")
    for (key, value) in defines.sorted(by: { $0.key.count > $1.key.count }) {
        body = body.replacingOccurrences(of: key, with: value)
    }

    var global: [String: String] = [:]
    var group: [String: String] = [:]
    var regions: [SFZRegion] = []
    var scope = "global"
    var props: [String: String] = [:]

    func close() {
        switch scope {
        case "global": global.merge(props) { $1 }
        case "group": group = props
        case "region":
            let merged = global.merging(group) { $1 }.merging(props) { $1 }
            guard let sample = merged["sample"] else { break }
            let num = { (k: String) in merged[k].flatMap(Double.init) }
            let keys: ClosedRange<Int>
            if let key = num("key") { keys = Int(key)...Int(key) }
            else { keys = Int(num("lokey") ?? 0)...Int(num("hikey") ?? 127) }
            regions.append(SFZRegion(
                sample: sample, keys: keys,
                velocities: Int(num("lovel") ?? 1)...Int(num("hivel") ?? 127),
                pitch: num("pitch_keycenter") ?? Double(keys.lowerBound),
                tune: num("tune") ?? 0, volume: num("volume") ?? 0,
                velocityTracks: (num("amp_veltrack") ?? 100) > 0))
        default: break
        }
        props = [:]
    }

    let tokens = body.split(separator: " ", omittingEmptySubsequences: true)
    for token in tokens {
        if token.hasPrefix("<") && token.hasSuffix(">") {
            close()
            scope = String(token.dropFirst().dropLast())
            if scope == "group" { group = [:] }
        } else if let eq = token.firstIndex(of: "=") {
            props[String(token[..<eq])] = String(token[token.index(after: eq)...])
        }
    }
    close()
    return regions
}
