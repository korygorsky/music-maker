// Lining the picture up with the sound, by tapping along.
import LumoraAudio
import LumoraCore
import Observation

/// The picture is drawn for when the device says its sound is heard. Where the device is wrong, this finds by how
/// much: turn it on, tap the beat as you hear it, and after a few steady taps the picture moves to match. What it
/// finds is kept, and used again next time.
@MainActor
@Observable
public final class LineUp {
    /// Taps are being taken for it (and not for the tempo).
    public private(set) var isOn = false
    /// The correction in use, in seconds: how much later the sound is than the device says.
    public private(set) var trim: Double
    /// How many of the taps it needs it has, while on.
    public var taps: Int { min(test.offsets.count, TapTest.tapsNeeded) }

    @ObservationIgnored private var test = TapTest()
    @ObservationIgnored private let engine: AudioEngine
    @ObservationIgnored private let store: KeyValueStore
    static let key = "pictureTrim"

    init(engine: AudioEngine, store: KeyValueStore) {
        self.engine = engine
        self.store = store
        let kept = (try? store.value(forKey: Self.key)).flatMap { $0 }.flatMap(Double.init) ?? 0
        trim = TapTest.corrected(0, by: kept.isFinite ? kept : 0)
        engine.pictureTrim = trim
    }

    public func toggle() {
        isOn.toggle()
        test = TapTest()
    }

    /// A tap on the beat as it was heard, at an event's timestamp (seconds on the host clock). Taps while
    /// nothing plays count for nothing.
    func tap(at time: Double) {
        guard isOn, let position = engine.heardPosition(atHost: time) else { return }
        test.tap(position: position, bpm: engine.bpm)
        guard let lateness = test.lateness else { return }
        trim = TapTest.corrected(trim, by: lateness)
        engine.pictureTrim = trim
        try? store.setValue(String(trim), forKey: Self.key) // if it can't be kept, it still holds until quit
        isOn = false
    }

    /// What the button says.
    public var label: String {
        if isOn { return taps == 0 ? "TAP THE BEAT AS YOU HEAR IT" : "KEEP TAPPING · \(taps)/\(TapTest.tapsNeeded)" }
        let ms = Int((trim * 1000).rounded())
        return ms == 0 ? "LINE UP" : "LINE UP · \(ms > 0 ? "+" : "")\(ms) MS"
    }
}
