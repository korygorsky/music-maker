// Renders a song offline and reports how its mix measures: loudness, peaks and balance.
//   swift run -c release lumora-measure [song.json] [--song NAME] [--say "sentence"]... [--seconds N]
//                                       [--wav out.wav] [--parts] [--synth-only] [--cached-only] [--json]
//   swift run -c release lumora-measure --calibrate
// song.json is a song, a kept song, or the app's whole songs file (then --song picks one by name). With no
// file it starts from an empty song. Each --say is read by the offline rules, in order, so a reference song
// can be written as the sentences that make it. Silent: nothing is played, and nothing is written but --wav.
// Recorded instruments come from the app's sample folder; one not there yet is downloaded as the app would
// (--synth-only never downloads; --cached-only uses what's
// already here and the built-in sound for the rest).
import AVFoundation
import Foundation
import LumoraAudio
import LumoraCore
import LumoraStudio

struct Usage: Error, CustomStringConvertible { var description: String }

struct Options {
    var file: String?
    var songName: String?
    var sentences: [String] = []
    var seconds: Double?
    var wav: String?
    var parts = false
    var synthOnly = false
    /// Use the recorded instruments already on this Mac, and the built-in sound for any that isn't.
    var cachedOnly = false
    /// Measure every instrument alone, as it comes, and print the engine's level table (never downloads).
    var calibrate = false
    var json = false

    init(_ arguments: [String]) throws {
        var rest = arguments[...]
        func value(for flag: String) throws -> String {
            guard let next = rest.popFirst() else { throw Usage(description: "\(flag) needs a value") }
            return next
        }
        while let argument = rest.popFirst() {
            switch argument {
            case "--song": songName = try value(for: argument)
            case "--say": sentences.append(try value(for: argument))
            case "--seconds":
                guard let n = Double(try value(for: argument)), n > 0 else { throw Usage(description: "--seconds needs a number above 0") }
                seconds = n
            case "--wav": wav = try value(for: argument)
            case "--parts": parts = true
            case "--synth-only": synthOnly = true
            case "--cached-only": cachedOnly = true
            case "--calibrate": calibrate = true
            case "--json": json = true
            default:
                guard !argument.hasPrefix("--"), file == nil else { throw Usage(description: "don't know what to do with \(argument)") }
                file = argument
            }
        }
    }
}

struct Report: Codable {
    var name: String
    var bpm: Double
    var key: String
    var parts: [String]
    var warnings: [String]
    var mix: MixMeasurement
    /// Each part alone through the same master, when asked for.
    var alone: [String: MixMeasurement]
}

func load(_ options: Options) throws -> (name: String, song: Song, takes: [MelodyTake]) {
    guard let file = options.file else { return ("new song", .empty(), []) }
    let data = try Data(contentsOf: URL(filePath: file))
    if let shelf = try? SongLibrary.songs(inFile: String(decoding: data, as: UTF8.self)) {
        let names = shelf.map(\.name).joined(separator: ", ")
        guard let wanted = options.songName else {
            guard shelf.count == 1 else { throw Usage(description: "\(file) holds \(shelf.count) songs; pick one with --song: \(names)") }
            return (shelf[0].name, shelf[0].song, shelf[0].takes)
        }
        guard let found = shelf.first(where: { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) else {
            throw Usage(description: "no song called \(wanted) in \(file): \(names)")
        }
        return (found.name, found.song, found.takes)
    }
    let decoder = JSONDecoder()
    if let kept = try? decoder.decode(StoredSong.self, from: data) { return (kept.name, kept.song, kept.takes) }
    return (URL(filePath: file).deletingPathExtension().lastPathComponent, try decoder.decode(Song.self, from: data), [])
}

func decibels(_ value: Double?, _ unit: String) -> String {
    value.map { String(format: "%.1f %@", $0, unit) } ?? "silent"
}

func line(_ m: MixMeasurement) -> String {
    "\(decibels(m.loudness, "LUFS")), true peak \(decibels(m.truePeak, "dBTP"))" + (m.clippedSamples > 0 ? ", \(m.clippedSamples) clipped" : "")
}

/// The recorded instruments already on this Mac: one not here is never downloaded.
func keptLibrary() -> SampleLibrary {
    struct NotKept: Error {}
    return SampleLibrary(cache: SampleCache(fetch: { _ in throw NotKept() }))
}

@MainActor
func run() async throws {
    let options = try Options(Array(CommandLine.arguments.dropFirst()))
    if options.calibrate { return print(try await Calibration.table(library: keptLibrary())) }
    let (name, start, takes) = try load(options)
    let (song, unheard) = SpokenSong.make(from: start, takes: takes, name: name, saying: options.sentences)
    guard song.tracks.contains(where: { !$0.muted }) else { throw Usage(description: "the song has no parts playing: nothing to measure") }

    let library: SampleLibrary? = options.synthOnly ? nil : options.cachedOnly ? keptLibrary() : SampleLibrary()
    var warnings = unheard
    if let library {
        // A recorded instrument that can't be had plays its built-in sound, which the mix expects to be told.
        for instrument in Set(song.tracks.filter { !$0.muted }.map(\.instrument)).sorted(by: { $0.rawValue < $1.rawValue }) {
            do { try await library.preload(instrument) } catch { warnings.append("\(instrument) plays its built-in sound: its recordings aren't on this Mac") }
        }
    }
    let audio = try await SongRender.render(song, takes: takes, seconds: options.seconds, library: library)
    if let wav = options.wav {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: audio.format.sampleRate, AVNumberOfChannelsKey: audio.format.channelCount,
                                       AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false]
        try AVAudioFile(forWriting: URL(filePath: wav), settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false).write(from: audio)
    }
    let mix = MixMeter.measure(audio)
    var alone: [String: MixMeasurement] = [:]
    if options.parts {
        for track in song.tracks where !track.muted {
            alone[track.id] = MixMeter.measure(try await SongRender.render(song, takes: takes, seconds: options.seconds, library: library, solo: track.id))
        }
    }
    let report = Report(name: name, bpm: song.bpm, key: song.key, parts: song.tracks.filter { !$0.muted }.map(\.id), warnings: warnings, mix: mix, alone: alone)

    if options.json {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try encoder.encode(report), as: UTF8.self))
        return
    }
    print("\(name) · \(Int(song.bpm)) bpm · \(song.key) · \(report.parts.count) parts · \(String(format: "%.1f", mix.seconds)) s")
    for warning in warnings { print("warning: \(warning)") }
    print("loudness   \(decibels(mix.loudness, "LUFS"))")
    print("true peak  \(decibels(mix.truePeak, "dBTP"))  (highest sample \(decibels(mix.samplePeak, "dBFS")), \(mix.clippedSamples) clipped)")
    print("balance    " + mix.bands.map { "\($0.name) \($0.share.map { String(format: "%.1f", $0) } ?? "none")" }.joined(separator: " · "))
    if !alone.isEmpty {
        print("each part alone:")
        for id in report.parts { if let m = alone[id] { print("  \(id.padding(toLength: 14, withPad: " ", startingAt: 0)) \(line(m))") } }
    }
    if let wav = options.wav { print("written to \(wav)") }
}

do {
    try await run()
} catch let usage as Usage {
    FileHandle.standardError.write(Data("lumora-measure: \(usage)\n".utf8))
    exit(64)
} catch {
    FileHandle.standardError.write(Data("lumora-measure: \(error.localizedDescription)\n".utf8))
    exit(1)
}
