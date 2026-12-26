import Testing
@testable import LumoraCore

/// Tapping along to find how late the sound really is.
struct TapTestTests {
    /// Taps on eight beats in a row at 120 bpm (a step is an eighth of a second), each `late` seconds after its beat.
    static func taps(_ late: [Double], from beat: Int = 3) -> TapTest {
        var test = TapTest()
        for (i, late) in late.enumerated() { test.tap(position: Double((beat + i) * 4) + late / 0.125, bpm: 120) }
        return test
    }

    static func near(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 0.0005 } ?? false }

    @Test func `steady taps after the beat read as that much lateness`() {
        #expect(Self.near(Self.taps(.init(repeating: 0.18, count: 8)).lateness, 0.18))
        // Wireless headphones can be most of a beat late: still the beat before, not an early tap on the next.
        #expect(Self.near(Self.taps(.init(repeating: 0.33, count: 8)).lateness, 0.33))
        // At another tempo the same lateness is a different stretch of the song.
        var slow = TapTest()
        for beat in 0..<8 { slow.tap(position: Double(beat * 4) + 0.2 / (60.0 / 80 / 4), bpm: 80) }
        #expect(Self.near(slow.lateness, 0.2))
    }

    @Test func `an eager hand, a little before the beat, reads as early`() {
        #expect(Self.near(Self.taps(.init(repeating: -0.03, count: 8)).lateness, -0.03))
    }

    @Test func `it waits for eight taps, and for them to be steady`() {
        #expect(Self.taps(.init(repeating: 0.18, count: 7)).lateness == nil)
        #expect(Self.taps([0.02, 0.21, 0.1, 0.3, 0.05, 0.25, 0.15, 0.33]).lateness == nil)
        // One stray tap among steady ones doesn't spoil it or move it.
        #expect(Self.near(Self.taps([0.18, 0.18, 0.02, 0.18, 0.19, 0.17, 0.18, 0.18]).lateness, 0.18))
        // A shaky start is forgotten once the latest eight are steady.
        #expect(Self.near(Self.taps([0.02, 0.3, 0.1] + .init(repeating: 0.15, count: 8)).lateness, 0.15))
    }

    @Test func `a reading adds to the correction it was taken under, within limits`() {
        #expect(TapTest.corrected(0.1, by: 0.05) == 0.15000000000000002 || abs(TapTest.corrected(0.1, by: 0.05) - 0.15) < 1e-9)
        #expect(TapTest.corrected(0.4, by: 0.3) == 0.5 && TapTest.corrected(0, by: -0.4) == -0.1)
        var test = TapTest()
        test.tap(position: 4, bpm: 0) // no tempo, no tap
        #expect(test.offsets.isEmpty)
    }
}
