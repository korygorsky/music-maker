// Plays the song (engine.ts): a 16th-note clock asks each track what to play, and each track runs through
// its own effects into a shared reverb, delay and master bus.
//
// The graph:
//   track source node (instrument + inserts + volume) ─┬─> dry mixer ───────────────┐
//                                                       ├─> reverb send ─> reverb ───┤
//                                                       └─> delay send ─> delay ─────┼─> bus (0.8) ─> compressor ─> limiter ─> out
//                                                                          └ 0.25 ─> reverb send
@preconcurrency import AVFoundation
import os
import Synchronization

@MainActor
public final class AudioEngine {
    /// How events reach the speakers: through the audio device, or rendered on demand into a buffer.
    public enum Mode: Sendable { case realtime, offline }

    public let mode: Mode
    public let sampleRate: Double
    public let library: SampleLibrary?

    private let engine = AVAudioEngine()
    private let format: AVAudioFormat
    private let scheduler: Scheduler
    private let dry = AVAudioMixerNode()
    private let reverbSend = AVAudioMixerNode()
    private let delaySend = AVAudioMixerNode()
    private let delayToReverb = AVAudioMixerNode()
    private let bus = AVAudioMixerNode()
    /// Apple's Reverb2. (AVAudioUnitReverb is the older Matrix Reverb, whose presets can't be set to a decay time.)
    private let reverb = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_Reverb2,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
    private let delay = AVAudioUnitDelay()
    private let compressor: AVAudioUnitEffect
    private let limiter: AVAudioUnitEffect
    private let clock: AVAudioSourceNode
    private let clockTime = ClockTime()
    private let duckPlan = OSAllocatedUnfairLock(initialState: DuckPlan())
    private var tracks: [String: TrackHandle] = [:]
    private var order: [String] = []
    private var listeners: [UUID: @MainActor (PlayedNote) -> Void] = [:]
    /// Offline: notes scheduled but not yet rendered, delivered once the render passes them.
    private var unheard: [PlayedNote] = []
    private var pumpTimer: DispatchSourceTimer?
    private var activity: NSObjectProtocol?
    private var loads: [Task<Void, Never>] = []
    private var generation = 0
    private var configObserver: NSObjectProtocol?

    /// Samples rendered offline so far (offline mode).
    public private(set) var renderedFrames: Int64 = 0

    /// - Parameters:
    ///   - mode: `.realtime` plays through the output device; `.offline` renders on demand with `render`.
    ///   - sampleRate: offline only; realtime uses the device's rate.
    ///   - library: where recorded instruments come from; nil plays every instrument's synth patch.
    public init(mode: Mode = .realtime, sampleRate offlineRate: Double = 48_000, library: SampleLibrary? = SampleLibrary()) throws {
        self.mode = mode
        self.library = library
        if mode == .offline {
            sampleRate = offlineRate
        } else {
            let hw = engine.outputNode.outputFormat(forBus: 0).sampleRate
            sampleRate = hw > 0 ? hw : 48_000
        }
        format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        scheduler = Scheduler(sampleRate: sampleRate)

        compressor = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_DynamicsProcessor,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
        limiter = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_PeakLimiter,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))

        clock = Self.makeClockNode(format: format, clockTime: clockTime)

        if mode == .offline {
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: AVAudioFrameCount(TrackRenderer.maxFrames))
        }
        try buildMasterBus()
        bpm = 120
        if mode == .offline {
            try engine.start()
        } else {
            configObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { try? self?.engine.start() }
            }
        }
    }

    // MARK: The master bus

    private func buildMasterBus() throws {
        for node in [dry, reverbSend, delaySend, delayToReverb, bus, reverb, delay, compressor, limiter] as [AVAudioNode] {
            engine.attach(node)
        }
        engine.attach(clock)

        // Reverb: Apple's Reverb2, set to the web app's 3.2 s room (Tone.Reverb decay 3.2, preDelay 0.02).
        set(reverb, kReverb2Param_DryWetMix, 100)
        set(reverb, kReverb2Param_DecayTimeAt0Hz, 3.2)
        set(reverb, kReverb2Param_DecayTimeAtNyquist, 2.0)
        set(reverb, kReverb2Param_MinDelayTime, 0.02)
        set(reverb, kReverb2Param_MaxDelayTime, 0.05)
        set(reverb, kReverb2Param_Gain, 2)
        // Delay: tempo-synced dotted eighths, feedback 0.38, fully wet.
        delay.wetDryMix = 100
        delay.feedback = 38
        delay.lowPassCutoff = 9000
        // Compressor (threshold -16 dB, gentle, 10 ms attack, 200 ms release) and a limiter at -1 dBFS.
        set(compressor, kDynamicsProcessorParam_Threshold, -16)
        set(compressor, kDynamicsProcessorParam_HeadRoom, 10)
        set(compressor, kDynamicsProcessorParam_ExpansionRatio, 1)
        set(compressor, kDynamicsProcessorParam_ExpansionThreshold, -100)
        set(compressor, kDynamicsProcessorParam_AttackTime, 0.01)
        set(compressor, kDynamicsProcessorParam_ReleaseTime, 0.2)
        set(compressor, kDynamicsProcessorParam_OverallGain, 0)
        set(limiter, kLimiterParam_AttackTime, 0.003)
        set(limiter, kLimiterParam_DecayTime, 0.05)
        set(limiter, kLimiterParam_PreGain, 1)

        try engine.connectNode(reverbSend, to: reverb, format: format)
        try engine.connectNode(delaySend, to: delay, format: format)
        try engine.connectNode(dry, to: bus, fromBus: 0, toBus: 0, format: format)
        try engine.connectNode(reverb, to: bus, fromBus: 0, toBus: 1, format: format)
        try engine.connectNode(delay, to: [AVAudioConnectionPoint(node: bus, bus: 2),
                                   AVAudioConnectionPoint(node: delayToReverb, bus: 0)], fromBus: 0, format: format)
        try engine.connectNode(delayToReverb, to: reverbSend, fromBus: 0, toBus: 0, format: format)
        delayToReverb.outputVolume = 0.25
        bus.outputVolume = 0.8
        try engine.connectNode(bus, to: compressor, format: format)
        try engine.connectNode(compressor, to: limiter, format: format)
        try engine.connectNode(limiter, to: engine.mainMixerNode, format: format)
        try engine.connectNode(clock, to: engine.mainMixerNode, fromBus: 0, toBus: 1, format: format)
        engine.mainMixerNode.outputVolume = Float(dbToGain(-1))
    }

    private func set(_ unit: AVAudioUnit, _ parameter: AudioUnitParameterID, _ value: Double) {
        let status = unit.withAudioUnit { (au: borrowing AudioUnit) in
            AudioUnitSetParameter(au, parameter, kAudioUnitScope_Global, 0, AudioUnitParameterValue(value), 0)
        }
        if status != noErr { Logger.audio.warning("AU parameter \(parameter) = \(value) failed: \(status)") }
    }

    // MARK: Transport

    /// Starts the audio device (realtime mode). Call once; playing starts with `play()`.
    public func start() throws {
        guard mode == .realtime else { return }
        if !engine.isRunning { try engine.start() }
        startPump()
    }

    /// Stops the audio device (realtime mode).
    public func shutdown() {
        pumpTimer?.cancel()
        pumpTimer = nil
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        engine.stop()
        endActivity()
    }

    public var bpm: Double {
        get { scheduler.bpm }
        set {
            scheduler.bpm = newValue
            delay.delayTime = 60 / scheduler.bpm * 0.75 // a dotted eighth
        }
    }

    public var isPlaying: Bool { scheduler.isPlaying }

    /// The step most recently scheduled (steps since play).
    public var currentStep: Int { scheduler.currentStep }

    /// The audio clock now, in seconds.
    public var now: Double { Double(clockTime.value.load(ordering: .acquiring)) / sampleRate }

    /// Starts the loop from bar 0, 50 ms from now.
    public func play() {
        scheduler.play(now: clockTime.value.load(ordering: .acquiring))
        if mode == .realtime { beginActivity() }
    }

    public func stop() {
        scheduler.stop()
        endActivity()
    }

    /// Where the notes come from: Core's `eventsAt` for each track and absolute step.
    public func setStepSource(_ source: @escaping StepSource) { scheduler.setSource(source) }

    /// The next bar line at least `minLead` seconds away, on the audio clock, and its bar number.
    public func nextBar(minLead: Double) -> (time: Double, bar: Int) {
        let (t, bar) = scheduler.nextBar(now: clockTime.value.load(ordering: .acquiring), minLead: minLead)
        return (Double(t) / sampleRate, bar)
    }

    public func barSeconds() -> Double { 60 / bpm * 4 }

    /// Turns the music down about 10 dB while someone sings, over 0.15 s from `time` (audio-clock seconds;
    /// nil: now), so the pitch tracker hears the voice. The played-note feed is unaffected.
    public func duck(_ on: Bool, at time: Double? = nil) {
        let at = time.map { Int64($0 * sampleRate) } ?? clockTime.value.load(ordering: .acquiring)
        duckPlan.withLock { $0 = DuckPlan(on: on, at: at) }
    }

    // MARK: Played notes

    /// Calls `listener` on the main actor for each event as it sounds. Returns a token: drop it to stop.
    public func onNote(_ listener: @escaping @MainActor (PlayedNote) -> Void) -> NoteSubscription {
        let id = UUID()
        listeners[id] = listener
        return NoteSubscription { [weak self] in Task { @MainActor in _ = self?.listeners.removeValue(forKey: id) } }
    }

    private func deliver(_ notes: [PlayedNote], now: Int64) {
        guard !notes.isEmpty else { return }
        if mode == .offline {
            unheard.append(contentsOf: notes)
            return
        }
        // `note.time` is when the track renders it; it's heard after the master chain and the device.
        let heardAfter = masterLatency + engine.outputNode.presentationLatency - Double(now) / sampleRate
        for note in notes {
            let wait = max(0, note.time + heardAfter)
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                MainActor.assumeIsolated { self?.listeners.values.forEach { $0(note) } }
            }
        }
    }

    // MARK: Tracks

    /// Brings the tracks in line with the song: adds, removes and updates them.
    public func setTracks(_ settings: [TrackSettings]) {
        let ids = Set(settings.map(\.id))
        for (id, handle) in tracks where !ids.contains(id) {
            tracks[id] = nil
            remove(handle)
        }
        for s in settings {
            if let handle = tracks[s.id] {
                update(handle, s)
            } else {
                do { tracks[s.id] = try add(s) } catch {
                    Logger.audio.error("couldn't add track \(s.id): \(String(describing: error))")
                }
            }
        }
        order = settings.map(\.id)
        scheduler.setTracks(order.compactMap { id in tracks[id].map { Scheduler.Slot(settings: $0.settings, queue: $0.renderer.queue) } })
        for handle in tracks.values { handle.prune() }
    }

    private func add(_ s: TrackSettings) throws -> TrackHandle {
        let renderer = TrackRenderer(sampleRate: sampleRate, duck: duckPlan)
        let node = Self.makeTrackNode(format: format, renderer: renderer)
        engine.attach(node)
        let dryBus = dry.nextAvailableInputBus, reverbBus = reverbSend.nextAvailableInputBus, delayBus = delaySend.nextAvailableInputBus
        try engine.connectNode(node, to: [AVAudioConnectionPoint(node: dry, bus: dryBus),
                                  AVAudioConnectionPoint(node: reverbSend, bus: reverbBus),
                                  AVAudioConnectionPoint(node: delaySend, bus: delayBus)], fromBus: 0, format: format)
        let handle = TrackHandle(settings: s, node: node, renderer: renderer, reverbBus: reverbBus, delayBus: delayBus)
        swapInstrument(handle, s)
        update(handle, s)
        return handle
    }

    private func update(_ handle: TrackHandle, _ s: TrackSettings) {
        if s.instrument != handle.settings.instrument {
            swapInstrument(handle, s) // gives the new instrument the lyrics
        } else if s.lyrics != handle.settings.lyrics {
            (handle.instrument as? FormantVoice)?.setLyrics(s.lyrics)
        }
        handle.settings = s
        let gain = s.muted ? 0 : pow(max(0, s.volume), 1.6)
        handle.renderer.inbox.withLockUnchecked { box in
            box.fx = s.fx
            box.gain = gain
        }
        // Post-fader sends, as engine.ts's: reverb 0.8 and delay 0.6 of the amounts.
        handle.node.destination(forMixer: reverbSend, bus: handle.reverbBus)?.volume = Float(s.fx.reverb * 0.8)
        handle.node.destination(forMixer: delaySend, bus: handle.delayBus)?.volume = Float(s.fx.delay * 0.6)
    }

    private func swapInstrument(_ handle: TrackHandle, _ s: TrackSettings) {
        generation += 1
        let synth = makeSynth(s.instrument, sampleRate: sampleRate)
        let dsp: InstrumentDSP
        if let library, let part = sampledPart(s.instrument) {
            let sampled = SampledInstrument(synth: synth, part: part, sampleRate: sampleRate)
            dsp = sampled
            let slot = sampled.incoming
            let load = Task.detached(priority: .userInitiated) {
                do {
                    let bank = try await library.bank(part.source)
                    slot.store(bank)
                } catch {
                    Logger.audio.warning("\(s.instrument.rawValue) samples didn't load, using its synth: \(String(describing: error))")
                }
            }
            loads.append(load)
        } else {
            dsp = synth
        }
        handle.instrument = dsp
        handle.keep(dsp, generation: generation)
        let g = generation
        handle.renderer.inbox.withLockUnchecked { $0.instrument = (dsp, g) }
        (dsp as? FormantVoice)?.setLyrics(s.lyrics)
    }

    private func remove(_ handle: TrackHandle) {
        handle.renderer.inbox.withLockUnchecked { $0.gain = 0 }
        if mode == .offline {
            engine.detach(handle.node)
        } else {
            // Let the 0.1 s fade finish first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [engine] in engine.detach(handle.node) }
        }
    }

    /// Waits until every recorded instrument asked for so far has loaded (or failed and fallen back).
    public func samplesLoaded() async {
        let pending = loads
        loads.removeAll()
        for task in pending { await task.value }
    }

    /// Whether this track is playing its recordings (false: its synth patch, while loading or for good).
    public func playsSamples(_ trackID: String) -> Bool {
        (tracks[trackID]?.instrument as? SampledInstrument)?.incoming.isLoaded ?? false
    }

    // MARK: Realtime scheduling

    private func startPump() {
        guard pumpTimer == nil else { return }
        pumpTimer = Self.makePump(scheduler: scheduler, clockTime: clockTime) { [weak self] played, now in
            self?.deliver(played, now: now)
        }
    }

    /// Keeps the scheduler's timer from being throttled (App Nap) while the music plays.
    private func beginActivity() {
        guard activity == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Playing music")
    }

    private func endActivity() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    // Render blocks and the pump's handler run off the main actor, so they are made outside it: a closure
    // formed in a main-actor method would be main-actor isolated, and Swift 6 traps when one runs elsewhere.

    private nonisolated static func makeClockNode(format: AVAudioFormat, clockTime: ClockTime) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, timestamp, frames, output in
            clockTime.value.store(Int64(timestamp.pointee.mSampleTime) + Int64(frames), ordering: .releasing)
            for buffer in UnsafeMutableAudioBufferListPointer(output) {
                if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            }
            return noErr
        }
    }

    private nonisolated static func makeTrackNode(format: AVAudioFormat, renderer: TrackRenderer) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, timestamp, frames, output in
            renderer.render(timestamp, frames: frames, output)
        }
    }

    /// Pumps the scheduler every 10 ms on its own high-priority queue; played notes go to the main actor.
    private nonisolated static func makePump(scheduler: Scheduler, clockTime: ClockTime,
                                             deliver: @escaping @MainActor ([PlayedNote], Int64) -> Void) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: DispatchQueue(label: "lumora.scheduler", qos: .userInteractive))
        timer.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(2))
        timer.setEventHandler {
            let now = clockTime.value.load(ordering: .acquiring)
            let played = scheduler.pump(now: now)
            if !played.isEmpty { Task { @MainActor in deliver(played, now) } }
        }
        timer.resume()
        return timer
    }

    // MARK: Offline rendering

    /// Renders `seconds` more of the song (offline mode), scheduling as it goes exactly as the realtime
    /// pump would. Returns the audio; appends it to `file` if given.
    @discardableResult
    public func render(seconds: Double, into file: AVAudioFile? = nil) throws -> AVAudioPCMBuffer {
        precondition(mode == .offline, "render(seconds:) needs an offline engine")
        let total = AVAudioFrameCount(seconds * sampleRate)
        let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: total)!
        let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
        while out.frameLength < total {
            let now = engine.manualRenderingSampleTime
            deliver(scheduler.pump(now: now), now: now)
            let frames = min(512, total - out.frameLength)
            let status = try engine.renderOffline(frames, to: chunk)
            guard status == .success else { throw AudioEngineError.render(status.rawValue) }
            for c in 0..<2 {
                (out.floatChannelData![c] + Int(out.frameLength)).update(from: chunk.floatChannelData![c], count: Int(chunk.frameLength))
            }
            out.frameLength += chunk.frameLength
            renderedFrames += Int64(chunk.frameLength)
            clockTime.value.store(engine.manualRenderingSampleTime, ordering: .releasing)
            deliverHeard(upTo: Double(engine.manualRenderingSampleTime) / sampleRate - masterLatency)
        }
        try file?.write(from: out)
        return out
    }

    private func deliverHeard(upTo time: Double) {
        guard unheard.contains(where: { $0.time < time }) else { return }
        let due = unheard.filter { $0.time < time }.sorted { $0.time < $1.time }
        unheard.removeAll { $0.time < time }
        for note in due { listeners.values.forEach { $0(note) } }
    }

    /// The latency of the master chain (compressor and limiter look ahead), in seconds.
    public var masterLatency: Double { compressor.latency + limiter.latency + bus.latency }
}

/// A played-note subscription; the listener stops when this is cancelled or released.
public final class NoteSubscription: Sendable {
    private let cancelAction: @Sendable () -> Void
    init(_ cancel: @escaping @Sendable () -> Void) { cancelAction = cancel }
    public func cancel() { cancelAction() }
    deinit { cancelAction() }
}

public enum AudioEngineError: Error { case render(Int) }

/// The newest sample time rendered, written by the clock node on the render thread.
final class ClockTime: Sendable {
    let value = Atomic<Int64>(0)
}

/// The main side of one track: its node and renderer, and the instruments the render thread may still hold.
@MainActor
final class TrackHandle {
    var settings: TrackSettings
    let node: AVAudioSourceNode
    let renderer: TrackRenderer
    let reverbBus: AVAudioNodeBus
    let delayBus: AVAudioNodeBus
    var instrument: InstrumentDSP?
    private var kept: [(generation: Int, dsp: InstrumentDSP)] = []

    init(settings: TrackSettings, node: AVAudioSourceNode, renderer: TrackRenderer, reverbBus: AVAudioNodeBus, delayBus: AVAudioNodeBus) {
        self.settings = settings
        self.node = node
        self.renderer = renderer
        self.reverbBus = reverbBus
        self.delayBus = delayBus
    }

    func keep(_ dsp: InstrumentDSP, generation: Int) { kept.append((generation, dsp)) }

    /// Lets go of instruments the render thread has finished with, so none is freed on that thread.
    func prune() {
        let released = renderer.released.load(ordering: .acquiring)
        kept.removeAll { $0.generation <= released && $0.dsp !== instrument }
    }
}

extension Logger {
    static let audio = Logger(subsystem: "ca.gorsky.lumora", category: "audio")
}
