import Foundation
import Testing
@testable import LumoraVisuals

struct FrameClockTests {
    @Test func theFirstTickIsZeroAndLaterTicksAreTheGap() {
        var clock = FrameClock()
        #expect(clock.advance(to: 100) == 0)
        #expect(clock.advance(to: 100.016) == 100.016 - 100)
        #expect(abs(clock.elapsed - 0.016) < 1e-9)
    }

    @Test func aHitchIsCappedAtFiftyMilliseconds() {
        var clock = FrameClock()
        _ = clock.advance(to: 10)
        #expect(clock.advance(to: 10.4) == FrameClock.maxStep)
        #expect(abs(clock.elapsed - 0.05) < 1e-12)
    }

    @Test func timeGoingBackwardsIsAZeroStep() {
        var clock = FrameClock()
        _ = clock.advance(to: 10)
        #expect(clock.advance(to: 9.9) == 0)
    }

    @Test func aRestartedClockDoesNotCountTheTimeAway() {
        var clock = FrameClock()
        _ = clock.advance(to: 10)
        _ = clock.advance(to: 10.016)
        clock.restart()
        #expect(clock.advance(to: 500) == 0)
        #expect(clock.advance(to: 500.008) == 500.008 - 500)
        #expect(abs(clock.elapsed - 0.024) < 1e-9)
    }
}

struct EasingTests {
    @Test func energyEasesFifteenPercentPerSixtiethLikeTheWebVersion() {
        let after = Easing.follow(0, toward: 1, dt: 1.0 / 60, ratePerSecond: Easing.energyFollowPerSecond)
        #expect(abs(after - 0.15) < 1e-6)
    }

    @Test(arguments: [30.0, 60.0, 120.0, 144.0])
    func easingIsTheSameAtAnyFrameRate(fps: Double) {
        var energy: Float = 0, kick: Float = 1, scale: Float = 1
        for _ in 0..<Int(fps / 2) {
            energy = Easing.follow(energy, toward: 1, dt: 1 / fps, ratePerSecond: Easing.energyFollowPerSecond)
            kick = Easing.decay(kick, dt: 1 / fps, ratePerSecond: Easing.kickDecayPerSecond)
            scale *= Easing.shrink(dt: 1 / fps)
        }
        // Half a second, however it's sliced.
        #expect(abs(energy - Float(1 - pow(0.85, 30))) < 1e-4)
        #expect(abs(kick - Float(exp(-3.0))) < 1e-4)
        #expect(abs(scale - Float(pow(0.97, 30))) < 1e-4)
    }
}

struct NoteReleaseTests {
    private func note(at time: Double, _ midi: Int = 60) -> PlayedNote {
        PlayedNote(role: .keys, sound: .pitched([midi]), velocity: 1, duration: 0.1, time: time)
    }

    @Test func dueNotesComeOutInTimeOrderAndFutureOnesWait() {
        var pending = [note(at: 10.02, 2), note(at: 9.99, 1), note(at: 10.2, 3)]
        let due = NoteRelease.takeDue(from: &pending, by: 10.05)
        #expect(due.map(\.sound) == [.pitched([1]), .pitched([2])])
        #expect(pending.map(\.time) == [10.2])
    }

    @Test func aNoteExactlyOnTheFrameIsDue() {
        var pending = [note(at: 5)]
        #expect(NoteRelease.takeDue(from: &pending, by: 5).count == 1)
        #expect(pending.isEmpty)
    }

    @Test func staleNotesAreDroppedNotDrawn() {
        var pending = [note(at: 1), note(at: 9.8), note(at: 9.74)]
        let due = NoteRelease.takeDue(from: &pending, by: 10)
        #expect(due.map(\.time) == [9.8])
        #expect(pending.isEmpty)
    }

    @Test func theInputPassesTempoAndClampedEnergy() {
        let input = TunnelInput()
        input.setTempo(128)
        input.setEnergy(3)
        input.play(note(at: 1))
        let frame = input.take(dueBy: 1.01)
        #expect(frame.bpm == 128)
        #expect(frame.energy == 1)
        #expect(frame.notes.count == 1)
    }

    @Test func theInputDropsTheOldestBeyondCapacity() {
        let input = TunnelInput()
        for i in 0..<(NoteRelease.capacity + 10) { input.play(note(at: 50 + Double(i) * 1e-5)) }
        let frame = input.take(dueBy: 50.1)
        #expect(frame.notes.count == NoteRelease.capacity)
        #expect(frame.notes.first?.time == 50 + 10 * 1e-5)
    }
}

struct RenderScaleTests {
    @Test func smallDrawablesRenderAtFullSize() {
        #expect(RenderScale.sceneSize(width: 2560, height: 1440) == (2560, 1440))
    }

    @Test func a6KDrawableIsScaledToTheBudgetKeepingItsShape() {
        let size = RenderScale.sceneSize(width: 6016, height: 3384)
        #expect(size.width * size.height <= RenderScale.scenePixelBudget)
        #expect(size.width * size.height > RenderScale.scenePixelBudget * 99 / 100)
        #expect(abs(Double(size.width) / Double(size.height) - 6016.0 / 3384.0) < 0.002)
    }

    @Test func aZeroSizedDrawableStillGetsAPixel() {
        #expect(RenderScale.sceneSize(width: 0, height: 0) == (1, 1))
    }
}

struct BloomTests {
    @Test func mipsHalveFromHalfTheSceneRoundingUp() {
        let sizes = Bloom.mipSizes(width: 1001, height: 600)
        #expect(sizes.map(\.width) == [501, 251, 126, 63, 32])
        #expect(sizes.map(\.height) == [300, 150, 75, 38, 19])
    }

    @Test(arguments: Bloom.kernelRadii)
    func eachKernelKeepsBrightnessAndFitsTheShader(radius: Int) {
        let kernel = BloomKernel(radius: radius)
        #expect(kernel.offsets.count == radius / 2)
        #expect(kernel.offsets.count <= BloomKernel.maxPairs)
        // A Gaussian cut at 3 sigma keeps about 99.7% of its weight.
        #expect(abs(kernel.totalWeight - 1) < 0.02)
    }

    @Test func pairedTapsSitBetweenTheirTwoTexels() {
        let kernel = BloomKernel(radius: 6)
        #expect(kernel.offsets.count == 3)
        for (i, offset) in kernel.offsets.enumerated() {
            #expect(offset >= Float(2 * i + 1) && offset <= Float(2 * i + 2))
        }
    }

    @Test func parametersPointOneTexelAlongTheDirection() {
        let p = BloomKernel(radius: 10).parameters(direction: [0, 1], size: (200, 100))
        #expect(p.setup.x == 0)
        #expect(p.setup.y == 0.01)
        #expect(p.setup.w == 5)
        #expect(MemoryLayout<BlurParameters>.stride == 16 * 13)
    }
}
