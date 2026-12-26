import Testing
@testable import LumoraCore

/// Tapping along to find how late the sound really is.
struct TapTestTests {
    /// Taps on beats in a row at 120 bpm (a step is an eighth of a second), each `late` seconds after its beat.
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

    @Test func `what can be read runs from a quarter beat early to three quarters late, and wraps past that`() {
        // At 120 bpm a beat is half a second: 370 ms late is read; 380 ms reads as 120 ms early.
        #expect(Self.near(Self.taps(.init(repeating: 0.37, count: 8)).lateness, 0.37))
        #expect(Self.near(Self.taps(.init(repeating: 0.38, count: 8)).lateness, -0.12))
        // Steady tapping between the beats reads as half a beat late.
        #expect(Self.near(Self.taps(.init(repeating: 0.25, count: 8)).lateness, 0.25))
    }

    @Test func `an eager hand, a little before the beat, reads as early`() {
        #expect(Self.near(Self.taps(.init(repeating: -0.03, count: 8)).lateness, -0.03))
    }

    @Test func `it waits for eight taps, and for them to be steady`() {
        #expect(Self.taps(.init(repeating: 0.18, count: 7)).lateness == nil)
        #expect(Self.taps([0.02, 0.21, 0.1, 0.3, 0.05, 0.25, 0.15, 0.33]).lateness == nil)
        // One stray tap among steady ones doesn't spoil it or move it.
        #expect(Self.near(Self.taps([0.18, 0.18, 0.02, 0.18, 0.19, 0.17, 0.18, 0.18]).lateness, 0.18))
        #expect(Self.taps([0.02, 0.21, 0.1, 0.3, 0.05, 0.25, 0.15, 0.33]).isUnsteady && !Self.taps([0.1]).isUnsteady)
        // A shaky start is forgotten once the latest eight are steady.
        #expect(Self.near(Self.taps([0.02, 0.3, 0.1] + .init(repeating: 0.15, count: 8)).lateness, 0.15))
    }

    @Test func `a reading adds to the correction it was taken under, within limits`() {
        #expect(Self.near(TapTest.corrected(0.1, by: 0.05), 0.15))
        #expect(TapTest.inRange(.nan) == 0 && TapTest.inRange(.infinity) == 0 && TapTest.inRange(2) == 0.5)
        #expect(TapTest.corrected(0.4, by: 0.3) == 0.5 && TapTest.corrected(0, by: -0.4) == -0.1)
        var test = TapTest()
        test.tap(position: 4, bpm: 0) // no tempo, no tap
        #expect(test.offsets.isEmpty)
    }
}
