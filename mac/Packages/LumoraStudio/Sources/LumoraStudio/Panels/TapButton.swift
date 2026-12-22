// The TAP button (src/ui/tapButton.ts): tap on the beat, and the tempo follows the average of the last 10 taps.
// While a run of taps is going it shows the estimate settling; afterwards, the song's tempo.
import Foundation
import LumoraCore
import Observation

@MainActor
@Observable
public final class TapButton {
    /// The tempo shown: the run's estimate to a tenth, or the song's.
    public private(set) var tempo = "120"
    /// "· 3/10" during a run.
    public private(set) var count = ""
    /// Goes up with each tap, to flash the button.
    public private(set) var beats = 0

    @ObservationIgnored private var tapper = TapTempo()
    @ObservationIgnored private var run: TapTempo.Reading?
    @ObservationIgnored private var songTempo: Double?
    @ObservationIgnored private var idle: ScheduledWork?
    @ObservationIgnored private let scheduler: Scheduler
    /// A new estimate, from the second tap of a run on.
    @ObservationIgnored var onTempo: (Double) -> Void = { _ in }
    /// The run ended (a pause): its last estimate.
    @ObservationIgnored var onRunEnd: (TapTempo.Reading) -> Void = { _ in }

    init(scheduler: Scheduler) { self.scheduler = scheduler }

    /// One tap, at a time in seconds (an event's timestamp, so a busy main thread doesn't shift the beat).
    func tap(at time: Double) {
        beats += 1
        if let reading = tapper.tap(at: time * 1000) {
            run = reading
            tempo = String(format: "%.1f", reading.bpm)
            count = "· \(reading.taps)/\(TapTempo.window)"
            onTempo(reading.bpm)
        } else {
            count = "· 1"
        }
        idle?.cancel()
        // The same pause that makes TapTempo start a new run ends this one.
        idle = scheduler.schedule(after: .milliseconds(Int(TapTempo.resetMilliseconds))) { [weak self] in self?.endRun() }
    }

    /// The song's tempo, shown whenever a run of taps isn't showing its own estimate.
    func showTempo(_ bpm: Double) {
        songTempo = bpm
        if run == nil { render() }
    }

    /// Drops a run in progress without reporting it (another song was opened).
    func reset() {
        idle?.cancel()
        tapper.reset()
        run = nil
        render()
    }

    private func render() {
        tempo = songTempo.map(numberText) ?? "120"
        count = ""
    }

    private func endRun() {
        let ended = run
        reset()
        if let ended { onRunEnd(ended) }
    }
}
