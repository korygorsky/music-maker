// Plays the song (engine.ts): a 16th-note clock asks each track what to play, and each track runs through
// its own effects into a shared reverb, delay and master bus.
//
// The graph:
//   track source node (instrument + inserts + volume) ─┬─> dry mixer ───────────────┐
//                                                       ├─> reverb send ─> reverb ───┤
//                                                       └─> delay send ─> delay ─────┼─> bus (0.8) ─> compressor ─> limiter ─> out
//                                                                          └ 0.25 ─> reverb send
@preconcurrency import AVFoundation
import LumoraCore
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
    /// Changes nothing: it's where the energy meter listens to the bus.
    private let listeningPost = AVAudioUnitEQ(numberOfBands: 1)
    private let compressor: AVAudioUnitEffect
    private let limiter: AVAudioUnitEffect
    /// Between the compressor and the limiter: where the mix's make-up is applied.
    private let master = AVAudioMixerNode()

    /// The most the make-up can add, in dB.
    public nonisolated static let mostMakeup = 12.0

    /// What the mix adds after the compressor to bring the whole song to its loudness, in dB, from here on:
    /// the limiter after it catches what that pushes over. A mixer can only turn down, so the limiter is
    /// driven by the most there is and the mixer takes off the rest; its volume glides, so a change is a
    /// short ramp, not a step. `show` brings a song's make-up in with its notes.
    public var makeup = 0.0 {
        didSet { master.outputVolume = Float(dbToGain(min(makeup, Self.mostMakeup) - Self.mostMakeup)) }
    }
    private let clock: AVAudioSourceNode
    private let clockTime = ClockTime()
    private let duckPlan: OSAllocatedUnfairLock<DuckPlan>
    private let meter: EnergyMeter
    /// The master level after the limiter; 0 when the engine was made silent.
    private let outputGain: Double
    private let levelled: Bool
    private var tracks: [String: TrackHandle] = [:]
    private var order: [String] = []
    /// The parts a change waiting for its bar line will bring, and the number that change goes by in the clock.
    private var onItsWay: (id: Int, settings: [TrackSettings], makeup: Double?)?
    /// Counts every `show`, so a landing can tell whether it is still the latest word.
    private var shown = 0
    private var listeners: [UUID: @MainActor (PlayedNote, Double) -> Void] = [:]
    /// Offline: what to do once the render passes these times.
    private var waiting: [(time: Double, work: @MainActor () -> Void)] = []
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
    ///   - silent: run everything (the clock, the note feed, the energy) but send the device silence.
    ///   - levelled: bring every instrument to one loudness before the mix places it (`InstrumentLevel`). Off
    ///     only to measure the instruments as they come.
    public init(mode: Mode = .realtime, sampleRate offlineRate: Double = 48_000, library: SampleLibrary? = SampleLibrary(),
                silent: Bool = false, levelled: Bool = true) throws {
        self.mode = mode
        self.library = library
        self.levelled = levelled
        // The limiter holds samples to full scale; the peaks between samples run a little over
        // (1.3 dB at the most measured, on synth drums), so the ceiling sits 1.5 dB under the -1 dB the mix promises.
        outputGain = silent ? 0 : dbToGain(-2.5)
        if mode == .offline {
            sampleRate = offlineRate
        } else {
            let hw = engine.outputNode.outputFormat(forBus: 0).sampleRate
            sampleRate = hw > 0 ? hw : 48_000
        }
        format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        scheduler = Scheduler(sampleRate: sampleRate)
        duckPlan = OSAllocatedUnfairLock(initialState: DuckPlan())
        meter = mode == .offline ? try EnergyMeter(sampleRate: sampleRate, duck: duckPlan)
            : try EnergyMeter(sampleRate: sampleRate, duck: duckPlan, clock: { AVAudioTime.seconds(forHostTime: mach_absolute_time()) })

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
            clockTime.heardDelay = heardDelay
        } else {
            configObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.deviceChanged() }
            }
        }
    }

    // MARK: The master bus

    private func buildMasterBus() throws {
        for node in [dry, reverbSend, delaySend, delayToReverb, bus, reverb, delay, listeningPost, compressor, master, limiter] as [AVAudioNode] {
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
        set(limiter, kLimiterParam_PreGain, 1 + Self.mostMakeup)
        master.outputVolume = Float(dbToGain(-Self.mostMakeup))

        try engine.connectNode(reverbSend, to: reverb, format: format)
        try engine.connectNode(delaySend, to: delay, format: format)
        try engine.connectNode(dry, to: bus, fromBus: 0, toBus: 0, format: format)
        try engine.connectNode(reverb, to: bus, fromBus: 0, toBus: 1, format: format)
        try engine.connectNode(delay, to: [AVAudioConnectionPoint(node: bus, bus: 2),
                                   AVAudioConnectionPoint(node: delayToReverb, bus: 0)], fromBus: 0, format: format)
        try engine.connectNode(delayToReverb, to: reverbSend, fromBus: 0, toBus: 0, format: format)
        delayToReverb.outputVolume = 0.25
        bus.outputVolume = 0.8
        try engine.connectNode(bus, to: listeningPost, format: format)
        try meter.listen(to: listeningPost)
        try engine.connectNode(listeningPost, to: compressor, format: format)
        try engine.connectNode(compressor, to: master, format: format)
        try engine.connectNode(master, to: limiter, format: format)
        try engine.connectNode(limiter, to: engine.mainMixerNode, format: format)
        try engine.connectNode(clock, to: engine.mainMixerNode, fromBus: 0, toBus: 1, format: format)
        engine.mainMixerNode.outputVolume = Float(outputGain)
    }

    private func set(_ unit: AVAudioUnit, _ parameter: AudioUnitParameterID, _ value: Double) {
        let status = unit.withAudioUnit { (au: borrowing AudioUnit) in
            AudioUnitSetParameter(au, parameter, kAudioUnitScope_Global, 0, AudioUnitParameterValue(value), 0)
        }
        if status != noErr { Logger.audio.warning("AU parameter \(parameter) = \(value) failed: \(status)") }
    }

    // MARK: Transport

    /// Starts the audio device, or starts it again after it stopped. Playing starts with `play()`.
    public func start() throws {
        if !engine.isRunning { try engine.start() }
        if mode == .realtime { startPump() }
        // Here because this is where a new device is taken up: `deviceChanged` comes through too.
        clockTime.heardDelay = heardDelay
    }

    /// How long after a moment on the audio clock the picture takes it to be heard.
    private var heardDelay: Double { masterLatency + outputLatency + pictureTrim }

    /// How much later the sound is heard than the device says, in seconds: some outputs, wireless ones above
    /// all, report less delay than they have. It moves what is shown: `heardPosition`, and when listeners are
    /// told a note is heard. It moves no sound, and not when a sung take is taken to have been heard: a tapped
    /// reading has the tapper's own earliness in it. One value for every device. `TapTest` finds it.
    public var pictureTrim: Double = 0 {
        didSet { clockTime.heardDelay = heardDelay }
    }

    /// Whether the audio clock is moving. False until `start()` (offline engines start themselves), and once
    /// the sound has stopped for good.
    public var isRunning: Bool { engine.isRunning }

    /// The output device changed, or its settings did, which stops the sound. It has been started again, or the
    /// error says why it couldn't be. Either way the audio clock may have started over: times taken from it
    /// before mean nothing now.
    public var onDeviceChange: (@MainActor ((any Error)?) -> Void)?

    private func deviceChanged() {
        guard pumpTimer != nil else { return } // not started yet
        duck(false) // it was to end at a time on the old clock
        do {
            try start()
            onDeviceChange?(nil)
        } catch {
            onDeviceChange?(error)
        }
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

    /// The tempo once any change on its way has landed.
    public var settledBpm: Double { scheduler.settledBpm }

    /// When a change to the song is heard.
    public enum Landing: Sendable {
        /// From the next step: for levels, effects and mutes, and whenever there is no bar to wait for.
        case now
        /// Whole, on the next bar line at least 150 ms away, the tempo easing over that bar. A change already
        /// waiting keeps its bar line and this one goes on top. While stopped it is the same as `now`.
        case onBar
    }

    /// Plays these parts, these notes and this tempo from here on. On the bar, the parts that stay take their
    /// new levels, effects and mutes at once; everything else waits: a part on its way out plays to the bar
    /// line, and a new part or a new instrument starts there, at the place in the mix it was given and with
    /// the make-up of the song it belongs to (nil leaves the make-up as it is).
    public func show(_ settings: [TrackSettings], source: @escaping StepSource, bpm: Double, makeup: Double? = nil, landing: Landing) {
        // What has landed in the clock is dealt with first, so this goes on top of the parts as they are.
        scheduler.takeLanded().map(didLand)
        shown += 1
        let newTempo = abs(scheduler.settledBpm - bpm) > 0.01 ? bpm : nil
        guard landing == .onBar, scheduler.isPlaying else {
            onItsWay = nil
            scheduler.setSource(source)
            if let newTempo { self.bpm = newTempo }
            if let makeup { self.makeup = makeup }
            return setTracks(settings)
        }
        let wanted = Dictionary(settings.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // A part made for an earlier waiting change that this one doesn't want was never heard: it can go now.
        for (id, handle) in tracks where !order.contains(id) && wanted[id] == nil {
            tracks[id] = nil
            remove(handle)
        }
        for id in order {
            guard let handle = tracks[id], let new = wanted[id] else { continue }
            var heardNow = handle.settings
            heardNow.volume = new.volume
            heardNow.muted = new.muted
            heardNow.fx = new.fx
            update(handle, heardNow)
        }
        for new in settings where tracks[new.id] == nil {
            do { tracks[new.id] = try add(new) } catch {
                Logger.audio.error("couldn't add track \(new.id): \(String(describing: error))")
            }
        }
        scheduler.setTracks(slots(order.compactMap { tracks[$0]?.settings }))
        onItsWay = (shown, settings, makeup)
        scheduler.land(id: shown, source: source, slots: slots(settings), bpm: newTempo, now: clockTime.value.load(ordering: .acquiring))
    }

    private func slots(_ settings: [TrackSettings]) -> [Scheduler.Slot] {
        settings.compactMap { s in tracks[s.id].map { Scheduler.Slot(settings: s, queue: $0.renderer.queue) } }
    }

    /// A waiting change has landed in the clock: the parts are now the ones it brought. What can be heard
    /// changing (a new instrument on a part that stays, a part going, the echo's time) follows when that bar
    /// line reaches the ear.
    private func didLand(_ landed: Scheduler.Landed) {
        if !landed.atOnce { onArrival?(.landed(step: landed.step)) }
        guard let (id, settings, makeup) = onItsWay, id == landed.id else { return }
        onItsWay = nil
        order = settings.map(\.id)
        let time = Double(landed.time) / sampleRate
        let shown = self.shown
        wait(until: heardAt(time) ?? time + masterLatency) { [weak self] in
            guard let self else { return }
            delay.delayTime = 60 / scheduler.steadyBpm * 0.75
            // Unless something newer has been shown since: this would put the old levels and make-up back.
            guard self.shown == shown else { return }
            if let makeup { self.makeup = makeup }
            let staying = Set(order).union(onItsWay?.settings.map(\.id) ?? [])
            for (id, handle) in tracks where !staying.contains(id) {
                tracks[id] = nil
                remove(handle)
            }
            for new in settings { tracks[new.id].map { update($0, new) } }
            for handle in tracks.values { handle.prune() }
        }
    }

    /// Told whenever the latest show's notes take over differently from how `arrival` said they would right after
    /// `show`: they landed on a bar line, the song stopped or jumped (whatever was waiting plays from there), or a
    /// take began or ended while they waited. A landing is always told before the next `show` is taken up, so it
    /// is about the show before. With `arrival`, this is everything a picture of the song needs to draw the notes
    /// that are heard at every step.
    public var onArrival: ((_ arrival: Arrival) -> Void)?

    /// How the latest show takes over, as things stand.
    public var arrival: Arrival { onItsWay == nil ? .now : .waiting(step: scheduler.landingStep) }

    /// Where the song is as heard at a host-clock moment (seconds, as `CACurrentMediaTime()`), in steps and parts
    /// of a step: the clock's position moved back by the master chain's and the device's delay and `pictureTrim`, so a picture drawn
    /// from it lines up with the ear. Call it from any thread. Nil while stopped and before the device has
    /// started. Offline there is no host clock: the moment is on the audio clock. Just after play or a jump it
    /// is a little before the step it starts from, so the first note is seen to arrive.
    public nonisolated func heardPosition(atHost host: Double) -> Double? {
        guard let zero = mode == .offline ? 0 : clockTime.hostAtZero else { return nil }
        return scheduler.position(now: Int64(((host - zero - clockTime.heardDelay) * sampleRate).rounded()), runUp: scheduler.startLead + clockTime.heardDelay)
    }

    /// The step a waiting change lands on at the earliest; nil when nothing is waiting.
    public var comingStep: Int? { scheduler.comingStep }

    /// Holds waiting changes back while a take is sung; they land on the first bar line after.
    public func holdLanding(_ on: Bool) {
        scheduler.takeLanded().map(didLand)
        scheduler.hold(on)
        if onItsWay != nil { onArrival?(arrival) }
    }

    public var isPlaying: Bool { scheduler.isPlaying }

    /// The step most recently scheduled (steps since play).
    public var currentStep: Int { scheduler.currentStep }

    /// Where the song is now, in steps and parts of a step since play, for drawing a playhead. Nil while stopped.
    public var position: Double? { scheduler.position(now: clockTime.value.load(ordering: .acquiring)) }

    /// Carries on from `step`, a twentieth of a second from now. Does nothing while stopped.
    public func seek(toStep step: Int) {
        scheduler.seek(to: step, now: clockTime.value.load(ordering: .acquiring))
        scheduler.takeLanded().map(didLand)
        onArrival?(.now)
    }

    /// The audio clock now, in seconds: the end of the last buffer rendered, so it moves a buffer at a time and
    /// runs a little ahead of what's coming out. To place a moment exactly, use `clockTime(atHost:)`.
    public var now: Double { Double(clockTime.value.load(ordering: .acquiring)) / sampleRate }

    /// The audio clock when the host clock read `host` (seconds, as `AVAudioTime.seconds(forHostTime:)`), from
    /// the times the device stamped on the latest buffer. Nil before the device has started, and offline.
    public func clockTime(atHost host: Double) -> Double? { clockTime.hostAtZero.map { host - $0 } }

    /// When a moment on the audio clock is heard, in host-clock seconds: once it's through the master chain and
    /// the device. Nil before the device has started, and offline.
    public func heardAt(_ time: Double) -> Double? {
        clockTime.hostAtZero.map { $0 + time + masterLatency + outputLatency }
    }

    /// How loud the music is, 0-1, for the visuals: the web app's average over its analyser's 64 bins, before
    /// the compressor and without the dip while someone sings. It moves with every 1/60 s of sound, and
    /// falls to nothing when the sound stops coming. Ask from any thread but the audio one.
    public nonisolated var energy: Double { meter.value }

    /// Starts the loop from bar 0, 50 ms from now.
    /// How long after `play()` the first note sounds.
    public var startLead: Double { scheduler.startLead }

    public func play() {
        scheduler.play(now: clockTime.value.load(ordering: .acquiring))
        if mode == .realtime { beginActivity() }
    }

    public func stop() {
        scheduler.stop()
        scheduler.takeLanded().map(didLand)
        endActivity()
        onArrival?(.now)
    }

    /// Where the notes come from: Core's `eventsAt` for each track and absolute step.
    public func setStepSource(_ source: @escaping StepSource) { scheduler.setSource(source) }

    /// The next bar line at least `minLead` seconds away, on the audio clock, and its bar number.
    public func nextBar(minLead: Double) -> (time: Double, bar: Int) {
        let (t, bar) = scheduler.nextBar(now: clockTime.value.load(ordering: .acquiring), minLead: minLead)
        return (Double(t) / sampleRate, bar)
    }

    /// How long a bar lasts: at the tempo an ease under way is heading for, since that is every bar after this one.
    public func barSeconds() -> Double { 60 / scheduler.steadyBpm * 4 }

    /// Turns the music down about 10 dB while someone sings, over 0.15 s from `time` (audio-clock seconds;
    /// nil: now), so the pitch tracker hears the voice. The played-note feed is unaffected.
    public func duck(_ on: Bool, at time: Double? = nil) {
        duckPlan.withLock { $0 = DuckPlan(on: on, at: time.map { Int64($0 * sampleRate) }) }
    }

    // MARK: Played notes

    /// Calls `listener` on the main actor for each event as soon as it's scheduled, about 100 ms early, with the
    /// moment it will be heard: host-clock seconds (offline, where there's no host clock, audio-clock seconds).
    /// For drawing, which wants to know in time for the right frame. Returns a token: drop it to stop.
    public func onSchedule(_ listener: @escaping @MainActor (PlayedNote, _ heardAt: Double) -> Void) -> NoteSubscription {
        subscribe(UUID(), listener)
    }

    /// Calls `listener` on the main actor for each event as it's heard. Returns a token: drop it to stop.
    public func onNote(_ listener: @escaping @MainActor (PlayedNote) -> Void) -> NoteSubscription {
        let id = UUID()
        return subscribe(id) { [weak self] note, heardAt in
            self?.wait(until: heardAt) { [weak self] in
                if self?.listeners[id] != nil { listener(note) }
            }
        }
    }

    private func subscribe(_ id: UUID, _ listener: @escaping @MainActor (PlayedNote, Double) -> Void) -> NoteSubscription {
        listeners[id] = listener
        return NoteSubscription { [weak self] in Task { @MainActor in _ = self?.listeners.removeValue(forKey: id) } }
    }

    private func deliver(_ notes: [PlayedNote]) {
        scheduler.takeLanded().map(didLand)
        guard !notes.isEmpty else { return }
        let toHeard = (heardAt(0) ?? masterLatency) + pictureTrim // asks the device, so once for them all
        for note in notes { listeners.values.forEach { $0(note, note.time + toHeard) } }
    }

    /// Runs `work` at `time`: host-clock seconds, or offline once the render has passed it on the audio clock.
    private func wait(until time: Double, _ work: @escaping @MainActor () -> Void) {
        guard mode == .realtime else { return waiting.append((time, work)) }
        let delay = max(0, time - AVAudioTime.seconds(forHostTime: mach_absolute_time()))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated(work) }
    }

    private func runWaiting(upTo time: Double) {
        guard waiting.contains(where: { $0.time < time }) else { return }
        let due = waiting.filter { $0.time < time }.sorted { $0.time < $1.time }
        waiting.removeAll { $0.time < time }
        due.forEach { $0.work() }
    }

    // MARK: Tracks

    /// Brings the tracks in line with the song: adds, removes and updates them.
    public func setTracks(_ settings: [TrackSettings]) {
        onItsWay = nil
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
        level(handle)
        // Post-fader sends, as engine.ts's: reverb 0.8 and delay 0.6 of the amounts.
        handle.node.destination(forMixer: reverbSend, bus: handle.reverbBus)?.volume = Float(s.fx.reverb * 0.8)
        handle.node.destination(forMixer: delaySend, bus: handle.delayBus)?.volume = Float(s.fx.delay * 0.6)
    }

    /// Sends the track's level, balance and effects to its renderer.
    private func level(_ handle: TrackHandle) {
        let s = handle.settings
        let dB = s.trim + (levelled ? InstrumentLevel.trim(s.instrument, as: s.role) : 0)
        let gain = s.muted ? 0 : InstrumentLevel.gain(ofVolume: s.volume) * dbToGain(dB)
        handle.renderer.inbox.withLockUnchecked { box in
            box.fx = s.fx
            box.gain = gain
            box.pan = s.pan
        }
    }

    private func swapInstrument(_ handle: TrackHandle, _ s: TrackSettings) {
        generation += 1
        let synth = makeSynth(s.instrument, sampleRate: sampleRate)
        let dsp: InstrumentDSP
        if let library, let part = sampledPart(s.instrument) {
            // The recordings take over at the synth's loudness, in the same block they start in.
            let sampled = SampledInstrument(synth: synth, part: part, sampleRate: sampleRate,
                                            matching: levelled ? InstrumentLevel.recordingsToSynth(s.instrument, as: s.role) : 0)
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
        pumpTimer = Self.makePump(scheduler: scheduler, clockTime: clockTime) { [weak self] played in self?.deliver(played) }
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
            clockTime.rendered(timestamp.pointee, frames: frames, sampleRate: format.sampleRate)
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
                                             deliver: @escaping @MainActor ([PlayedNote]) -> Void) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: DispatchQueue(label: "lumora.scheduler", qos: .userInteractive))
        timer.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(2))
        timer.setEventHandler {
            let played = scheduler.pump(now: clockTime.value.load(ordering: .acquiring))
            // A landing is taken on the main actor only, so it's always dealt with before the next show.
            if !played.isEmpty || scheduler.hasLanded { Task { @MainActor in deliver(played) } }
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
        while out.frameLength < total { try renderChunk(into: out, through: chunk, of: total) }
        try file?.write(from: out)
        return out
    }

    /// The same audio as `render(seconds:)`, sample for sample, for an app that is busy with other things: every
    /// `budget` of work it gives way, so drawing and listening go on between stretches of rendering. A build that
    /// renders slower than the song plays will still hold things up; it just never holds them for long.
    public func renderGivingWay(seconds: Double, budget: Duration = .milliseconds(6)) async throws -> AVAudioPCMBuffer {
        precondition(mode == .offline, "renderGivingWay(seconds:) needs an offline engine")
        let total = AVAudioFrameCount(seconds * sampleRate)
        let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: total)!
        let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
        let clock = ContinuousClock()
        var since = clock.now
        while out.frameLength < total {
            try renderChunk(into: out, through: chunk, of: total)
            if clock.now - since >= budget {
                await Task.yield()
                try Task.checkCancellation()
                since = clock.now
            }
        }
        return out
    }

    /// The next 512 frames, or what's left of `total`, scheduled and rendered onto the end of `out`.
    private func renderChunk(into out: AVAudioPCMBuffer, through chunk: AVAudioPCMBuffer, of total: AVAudioFrameCount) throws {
        deliver(scheduler.pump(now: engine.manualRenderingSampleTime))
        let frames = min(512, total - out.frameLength)
        let status = try engine.renderOffline(frames, to: chunk)
        guard status == .success else { throw AudioEngineError.render(status.rawValue) }
        for c in 0..<2 {
            (out.floatChannelData![c] + Int(out.frameLength)).update(from: chunk.floatChannelData![c], count: Int(chunk.frameLength))
        }
        out.frameLength += chunk.frameLength
        renderedFrames += Int64(chunk.frameLength)
        clockTime.value.store(engine.manualRenderingSampleTime, ordering: .releasing)
        runWaiting(upTo: now)
    }

    /// The latency of the master chain (compressor and limiter look ahead), in seconds.
    public var masterLatency: Double { compressor.latency + limiter.latency + bus.latency }

    /// How long the device takes to sound what it's given, in seconds (0 offline).
    public var outputLatency: Double { mode == .realtime ? engine.outputNode.presentationLatency : 0 }
}

/// A played-note subscription; the listener stops when this is cancelled or released.
public final class NoteSubscription: Sendable {
    private let cancelAction: @Sendable () -> Void
    init(_ cancel: @escaping @Sendable () -> Void) { cancelAction = cancel }
    public func cancel() { cancelAction() }
    deinit { cancelAction() }
}

public enum AudioEngineError: Error {
    case render(Int)
    case meter(OSStatus)
}

/// The audio clock, written by the clock node on the render thread.
final class ClockTime: Sendable {
    /// The end of the newest buffer rendered, as a sample time.
    let value = Atomic<Int64>(0)
    /// The host-clock seconds at sample time 0 (a Double's bits; 0 until a buffer with a host time is rendered).
    /// The device plays each buffer at the host time stamped on it, so this ties the two clocks together.
    private let anchor = Atomic<UInt64>(0)

    /// How long after a moment on this clock it is heard, in seconds: the master chain, the device, and the
    /// correction to what the device says. Written when the device starts or the correction changes, read by
    /// whoever draws.
    var heardDelay: Double {
        get { Double(bitPattern: delay.load(ordering: .acquiring)) }
        set { delay.store(newValue.bitPattern, ordering: .releasing) }
    }
    private let delay = Atomic<UInt64>(0)

    var hostAtZero: Double? {
        let bits = anchor.load(ordering: .acquiring)
        return bits == 0 ? nil : Double(bitPattern: bits)
    }

    func rendered(_ timestamp: AudioTimeStamp, frames: AVAudioFrameCount, sampleRate: Double) {
        value.store(Int64(timestamp.mSampleTime) + Int64(frames), ordering: .releasing)
        if timestamp.mFlags.contains(.hostTimeValid) {
            let host = AVAudioTime.seconds(forHostTime: timestamp.mHostTime)
            anchor.store((host - timestamp.mSampleTime / sampleRate).bitPattern, ordering: .releasing)
        }
    }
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
