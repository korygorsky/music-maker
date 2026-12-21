// Renders the 4-bar disco loop to a file, for listening:
//   swift run lumora-audio-demo [out.wav] [--loops N] [--synth-only]
// Silent: it renders offline and never plays anything. `--play` plays it through the output device
// instead (audible; only when asked).
import AVFoundation
import LumoraAudio
import LumoraAudioDemoSong

let args = CommandLine.arguments.dropFirst()
let synthOnly = args.contains("--synth-only")
let play = args.contains("--play")
let loops = args.firstIndex(of: "--loops").flatMap { i in args.dropFirst(i - args.startIndex + 1).first.flatMap { Int($0) } } ?? 2
let out = URL(filePath: args.first { !$0.hasPrefix("--") && Int($0) == nil } ?? "disco-loop.wav")

@MainActor
func run() async throws {
    let library: SampleLibrary? = synthOnly ? nil : SampleLibrary()
    if play {
        let engine = try AudioEngine(mode: .realtime, library: library)
        engine.setStepSource(DiscoLoop.source)
        engine.bpm = DiscoLoop.bpm
        engine.setTracks(DiscoLoop.tracks)
        await engine.samplesLoaded()
        try engine.start()
        engine.play()
        let seconds = Double(DiscoLoop.bars * loops) * engine.barSeconds()
        try await Task.sleep(for: .seconds(seconds + 3))
        engine.shutdown()
        return
    }

    let engine = try AudioEngine(mode: .offline, sampleRate: 48_000, library: library)
    engine.setStepSource(DiscoLoop.source)
    engine.bpm = DiscoLoop.bpm
    engine.setTracks(DiscoLoop.tracks)
    let started = Date()
    await engine.samplesLoaded()
    for track in DiscoLoop.tracks where library?.hasSamples(track.instrument) == true {
        print("\(track.id) (\(track.instrument.rawValue)): \(engine.playsSamples(track.id) ? "samples" : "synth (samples didn't load)")")
    }
    print(String(format: "samples ready in %.1f s", Date().timeIntervalSince(started)))

    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                                   AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
    let file = try AVAudioFile(forWriting: out, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    engine.play()
    let seconds = Double(DiscoLoop.bars * loops) * engine.barSeconds() + 2.5 // let the tails ring
    let t0 = Date()
    let audio = try engine.render(seconds: seconds, into: file)
    var peak: Float = 0
    for c in 0..<2 { for i in 0..<Int(audio.frameLength) { peak = max(peak, abs(audio.floatChannelData![c][i])) } }
    print(String(format: "rendered %.1f s in %.2f s (peak %.2f) -> %@", seconds, Date().timeIntervalSince(t0), peak, out.path))
}

try await run()
