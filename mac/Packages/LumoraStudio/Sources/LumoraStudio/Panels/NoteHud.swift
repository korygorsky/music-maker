// The live note display while someone sings (NoteHud in src/ui/overlays.ts).
import LumoraCore
import LumoraInput
import Observation

@MainActor
@Observable
public final class NoteHud {
    /// A reading as the display words it.
    public struct Display: Equatable, Sendable {
        public var letter = "–", octave = ""
        public var duration = "0.00s", durationDetail = "0 ms · – BEAT"
        /// The bar under the duration, 0-1: full at a second.
        public var held = 0.0
        public var frequency = "–", midi = "–", level = "–", cents = "0¢"
        /// The tuning needle, 0-1: in tune at 0.5.
        public var needle = 0.5
    }

    public private(set) var isVisible = false
    public private(set) var phase = "LIVE"
    /// The last note heard; it stays, dimmed, while nobody sings.
    public private(set) var display = Display()
    public private(set) var isSilent = true

    func show() {
        isVisible = true
        isSilent = true
    }

    func hide() { isVisible = false }

    func setPhase(_ text: String) { if phase != text { phase = text } }

    func update(_ reading: LiveReading?) {
        if isSilent != (reading == nil) { isSilent = reading == nil }
        if let reading { display = Display(reading) }
    }
}

extension NoteHud.Display {
    init(_ r: LiveReading) {
        let name = midiName(r.midi)
        let split = name.firstIndex { $0.isNumber || $0 == "-" } ?? name.endIndex
        letter = String(name[..<split])
        octave = String(name[split...])
        duration = "\(fixed(r.noteSeconds, 2))s"
        durationDetail = "\(Int((r.noteSeconds * 1000).rounded())) ms · \(r.beat) BEAT"
        held = min(1, r.noteSeconds)
        frequency = "\(fixed(r.hz, 1)) Hz"
        midi = "#\(r.midi)"
        level = "\(Int((r.level * 100).rounded()))%"
        cents = "\(r.cents > 0 ? "+" : "")\(r.cents)¢"
        needle = 0.5 + Double(r.cents) / 100
    }
}
