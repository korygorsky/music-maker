// A silent live check of the pitch tracker: sing into the mic and see the notes it heard. Plays nothing.
//
//   swift run lumora-input-check                    listen to the default input for 6 seconds
//   swift run lumora-input-check --seconds 10 --bpm 100
//   swift run lumora-input-check --list             the inputs it can open
//   swift run lumora-input-check --device <id>      listen to one of them
//   swift run lumora-input-check --save take.wav    also keep what the mic heard, to read again with --file
//   swift run lumora-input-check --file take.wav    read a recording instead of the mic
import Foundation
import LumoraCore
import LumoraInput
import Synchronization

struct Options {
    var seconds = 6.0
    var bpm = 120.0
    var device = defaultInputID
    var file: String?
    var save: String?
    var list = false

    init(_ args: [String]) {
        var it = args.makeIterator()
        while let arg = it.next() {
            switch arg {
            case "--seconds": seconds = Double(it.next() ?? "") ?? seconds
            case "--bpm": bpm = Double(it.next() ?? "") ?? bpm
            case "--device": device = it.next() ?? device
            case "--file": file = it.next()
            case "--save":
                guard let name = it.next() else { fail("--save needs a file name, such as take.wav") }
                save = name
            case "--list": list = true
            default:
                fail("Unknown option \(arg)")
            }
        }
        // Anything wrong with where a take goes is said here, before the singing.
        if let save {
            if file != nil { fail("--save keeps what the mic hears; it can't go with --file") }
            let url = URL(fileURLWithPath: save)
            if url.pathExtension.lowercased() != "wav" { fail("\(save) must end in .wav") }
            if FileManager.default.fileExists(atPath: url.path) { fail("\(save) already exists. Pick another name.") }
            if !FileManager.default.isWritableFile(atPath: url.deletingLastPathComponent().path) { fail("Can't write in the folder of \(save)") }
        }
    }
}

/// Says what's wrong with the options, and stops.
func fail(_ message: String) -> Never {
    print(message)
    exit(2)
}

/// Collects what the mic heard, from its audio thread.
final class Heard: Sendable {
    private let source = FrameSource()
    private let state = Mutex<(buffers: [MicSamples], frames: [PitchFrame])>(([], []))

    func push(_ samples: MicSamples) {
        let frames = source.push(samples)
        state.withLock {
            $0.buffers.append(samples)
            $0.frames += frames
        }
    }

    /// The frames, timed from the first sample.
    var frames: [PitchFrame] {
        let (buffers, frames) = state.withLock { $0 }
        let start = buffers.first?.hostTime ?? 0
        return frames.map { PitchFrame(time: $0.time - start, hz: $0.hz, level: $0.level) }
    }

    /// The sound itself, up to where the input changed its sample rate, if it did. An input switched at the same rate
    /// is joined on, so reading the file back can differ there from the live report.
    var audio: AudioFileSamples? {
        let buffers = state.withLock { $0.buffers }
        guard let rate = buffers.first?.sampleRate else { return nil }
        return AudioFileSamples(samples: buffers.prefix { $0.sampleRate == rate }.flatMap(\.samples), sampleRate: rate)
    }
}

func report(_ frames: [PitchFrame], bpm: Double) {
    var seg = NoteSegmenter()
    for f in frames { _ = seg.push(f) }
    seg.flush(at: frames.last?.time ?? 0)
    let voiced = frames.filter { $0.hz != nil }.count
    let loudest = frames.map(\.level).max() ?? 0
    print(String(format: "%d frames, %d with a pitch; loudest %.1f dBFS (singing counts from -48)", frames.count, voiced, 20 * log10(max(loudest, 1e-6))))
    if seg.notes.isEmpty { return print("No notes heard.") }
    print("Notes heard:")
    for n in seg.notes {
        let cents = Int(((n.midi - n.midi.rounded()) * 100).rounded())
        print(String(format: "  %6.2fs  %-4@ %+3d cents  %.2fs  level %.3f", n.start, midiName(Int(n.midi.rounded())) as NSString, cents, n.end - n.start, n.level))
    }
    let start = seg.notes[0].start
    let steps = Int(((frames.last!.time - start) / (60 / bpm / 4)).rounded(.up))
    let melody = quantize(seg.notes, start: start, bpm: bpm, totalSteps: max(1, steps))
    print("On a 16th grid at \(Int(bpm)) BPM, from the first note:")
    print("  " + melody.map { "\(midiName($0.midi))@\($0.step)+\($0.len)" }.joined(separator: "  "))
}

@MainActor
func main() async {
    let options = Options(Array(CommandLine.arguments.dropFirst()))
    if let file = options.file {
        do {
            let audio = try AudioFileSamples(contentsOf: URL(fileURLWithPath: file))
            var tracker = PitchTracker(sampleRate: audio.sampleRate)
            report(tracker.push(audio.samples), bpm: options.bpm)
        } catch {
            print("Can't read \(file): \(error)")
            exit(1)
        }
        return
    }
    let mic = Microphone(store: MemoryStore(), driver: SystemMicDriver())
    let heard = Heard()
    let listening = mic.listen { heard.push($0) }
    do {
        if options.device == defaultInputID { try await mic.open() } else { try await mic.use(options.device) }
    } catch {
        print("The mic won't open: \(error)")
        exit(1)
    }
    if case let .open(device, inputs, rate) = mic.status.state {
        if options.list {
            for input in inputs { print("\(input.id == device ? "*" : " ") \(input.label)  [--device \(input.id)]") }
            return
        }
        print("Listening to \(inputs.first { $0.id == device }?.label ?? device) at \(Int(rate)) Hz for \(Int(options.seconds)) s. Sing!")
    }
    try? await Task.sleep(for: .seconds(options.seconds))
    listening.cancel()
    mic.close()
    report(heard.frames, bpm: options.bpm)
    guard let save = options.save else { return }
    guard let audio = heard.audio else { return print("Nothing to save.") }
    do {
        try audio.write(to: URL(fileURLWithPath: save))
        print("Saved to \(save)")
    } catch {
        print("Can't save \(save): \(error)")
        exit(1)
    }
}

await main()
