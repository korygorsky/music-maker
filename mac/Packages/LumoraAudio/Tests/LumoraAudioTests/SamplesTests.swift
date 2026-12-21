import Foundation
import Synchronization
import Testing
@testable import LumoraAudio

@Suite("Sample cache")
struct SampleCacheTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "lumora-cache-\(UUID().uuidString)")

    final class Counter: Sendable {
        let count = Mutex(0)
    }

    @Test("downloads a file once and keeps it on disk")
    func downloadsOnce() async throws {
        let counter = Counter()
        let cache = SampleCache(directory: folder) { url in
            counter.count.withLock { $0 += 1 }
            return Data("sample bytes for \(url.lastPathComponent)".utf8)
        }
        let url = URL(string: "https://example.com/packs/Kick%2001.wav")!
        let first = try await cache.data(for: url)
        let second = try await cache.data(for: url)
        #expect(first == second)
        #expect(counter.count.withLock { $0 } == 1)
        let file = cache.localURL(for: url)
        #expect(file.path.hasSuffix("example.com/packs/Kick 01.wav"))
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("a new cache on the same folder reads from disk, offline")
    func readsFromDiskLater() async throws {
        let url = URL(string: "https://example.com/a/b.json")!
        _ = try await SampleCache(directory: folder) { _ in Data("{}".utf8) }.data(for: url)
        let offline = SampleCache(directory: folder) { _ in throw URLError(.notConnectedToInternet) }
        #expect(try await offline.data(for: url) == Data("{}".utf8))
    }

    @Test("concurrent requests for one file share a download")
    func sharesDownloads() async throws {
        let counter = Counter()
        let cache = SampleCache(directory: folder) { _ in
            counter.count.withLock { $0 += 1 }
            try await Task.sleep(for: .milliseconds(50))
            return Data([1, 2, 3])
        }
        let url = URL(string: "https://example.com/slow.bin")!
        try await withThrowingTaskGroup(of: Data.self) { group in
            for _ in 0..<8 { group.addTask { try await cache.data(for: url) } }
            for try await data in group { #expect(data == Data([1, 2, 3])) }
        }
        #expect(counter.count.withLock { $0 } == 1)
    }

    @Test("a failed download leaves nothing behind and is retried")
    func failureIsRetried() async throws {
        let counter = Counter()
        let cache = SampleCache(directory: folder) { _ in
            let n = counter.count.withLock { $0 += 1; return $0 }
            if n == 1 { throw URLError(.timedOut) }
            return Data([9])
        }
        let url = URL(string: "https://example.com/flaky.bin")!
        await #expect(throws: URLError.self) { try await cache.data(for: url) }
        #expect(!FileManager.default.fileExists(atPath: cache.localURL(for: url).path))
        #expect(try await cache.data(for: url) == Data([9]))
    }
}

@Suite("Sample maps")
struct SampleMapTests {
    @Test("key ranges split halfway between recorded notes, as smplr's spreadKeyRanges")
    func keyRanges() {
        let r = spreadKeyRanges([60, 48, 64])
        #expect(r.map(\.root) == [48, 60, 64])
        #expect(r.map(\.keys) == [0...54, 55...62, 63...127])
    }

    @Test("SFZ regions read keys, velocities, pitch centre, tune, volume and defines")
    func sfz() {
        let text = """
        #define $EXT flac
        <control> default_path=Samples/
        <global> amp_veltrack=0
        <group> lovel=1 hivel=37
        <region> lokey=33 hikey=35 pitch_keycenter=33 volume=-3.2 sample=a1pp.$EXT tune=-5 // comment
        <group> lovel=38 hivel=127
        <region> key=40 sample=e2ff.$EXT
        """
        let regions = parseSFZ(text)
        #expect(regions.count == 2)
        #expect(regions[0].sample == "a1pp.flac")
        #expect(regions[0].keys == 33...35 && regions[0].velocities == 1...37)
        #expect(regions[0].pitch == 33 && regions[0].tune == -5 && regions[0].volume == -3.2)
        #expect(regions[0].velocityTracks == false)
        #expect(regions[1].keys == 40...40 && regions[1].pitch == 40 && regions[1].velocities == 38...127)
    }

    @Test("note names", arguments: [("A0", 21), ("C4", 60), ("Bb3", 58), ("Db1", 25), ("C#4", 61), ("B-1", 11)])
    func noteNames(name: String, midi: Int) {
        #expect(Pitch.midi(named: name) == midi)
    }

    @Test("every sampled instrument has a source, and drum parts map their hits")
    func sources() {
        let sampled = Instrument.allCases.filter { sampledPart($0) != nil }
        #expect(sampled.count == 21)
        for instrument in sampled where instrument.playsHits {
            #expect(sampledPart(instrument)?.drums != nil, "\(instrument)")
        }
        #expect(sampledPart(.kit_909)?.drums?(.tom_low, 1)?.detune == -500)
        #expect(sampledPart(.kit_909)?.drums?(.perc, 1) == nil)
        #expect(sampledPart(.conga)?.drums?(.perc, 0.9)?.detune == 500)
    }

    @Test("the sampler plays a region at the right pitch and loops held notes")
    func samplerPitchAndLoop() {
        // A 100-frame ramp, looped over its middle, played an octave up for 0.1 s.
        let ramp = (0..<100).map { Float($0) / 100 }
        let bank = SampleBank(samples: [SampleData(mono: ramp, sampleRate: 48_000)],
                              regions: [SampleRegion(sample: 0, keys: 0...127, pitch: 60, loop: (20, 80), release: 0.01)])
        var sampler = Sampler(sampleRate: 48_000)
        sampler.start(bank: bank, region: 0, midi: 72, detuneCents: 0, velocity: 1, durationFrames: 4_800)
        var l = [Float](repeating: 0, count: 6_000), r = l
        sampler.render(bank: bank, gain: 1, left: &l, right: &r, frames: 6_000)
        #expect(abs(l[10] - 0.20) < 0.001) // twice the speed
        #expect(l[4_000] > 0.15 && l[4_000] < 0.85) // still looping long after the sample's end
        #expect(l[5_999] == 0) // released and faded
    }
}

/// Downloads and decodes every recorded instrument. Needs the network the first time (then the cache):
/// run with LUMORA_SAMPLE_TESTS=1.
@Suite("Sample libraries", .enabled(if: ProcessInfo.processInfo.environment["LUMORA_SAMPLE_TESTS"] == "1"))
struct SampleLibraryTests {
    @Test("each sampled instrument loads and sounds", arguments: Instrument.allCases.filter { sampledPart($0) != nil })
    func loads(instrument: Instrument) async throws {
        let part = try #require(sampledPart(instrument))
        let bank = try await SampleLibrary().bank(part.source)
        #expect(!bank.regions.isEmpty)
        let dsp = SampledInstrument(synth: makeSynth(instrument, sampleRate: 48_000), part: part, sampleRate: 48_000)
        dsp.incoming.bank.withLock { $0 = bank }
        let out = renderDSP(dsp, seconds: 1) { dsp in
            if instrument.playsHits {
                // Each distinct sound once (a percussion part plays one sound for every hit).
                var groups = Set<String>()
                for hit in DrumHit.allCases {
                    if let group = part.drums?(hit, 0.8)?.group, groups.insert(group).inserted { dsp.hit(hit, velocity: 0.8) }
                }
            } else {
                dsp.note(midi: 60, velocity: 0.8, durationFrames: 24_000, index: 0)
            }
        }
        #expect((dsp as SampledInstrument).hasSamples)
        let level = Measure.rms(out.left[...])
        #expect(level > 0.003, "\(instrument) rms \(level)")
        #expect(Measure.peak(out.left[...]) < 4)
        if case .drumMachine = part.source {
            for hit in DrumHit.allCases {
                if let group = part.drums?(hit, 0.8)?.group { #expect(bank.groups[group] != nil, "\(instrument): no \(group)") }
            }
        }
    }
}
