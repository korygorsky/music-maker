import Foundation
import Testing
@testable import LumoraVisuals

/// Played notes to what they launch in the tunnel, against the numbers in `src/visuals/tunnel.ts`.
struct NoteMappingTests {
    private func note(_ role: TunnelRole, _ sound: TunnelNote.Sound, velocity: Float = 1, duration: Double = 0.25) -> TunnelNote {
        TunnelNote(role: role, sound: sound, velocity: velocity, duration: duration, time: 0)
    }

    private func blocks(_ effect: NoteEffect) -> [Block] {
        if case .blocks(let blocks) = effect { return blocks }
        Issue.record("expected blocks, got \(effect)")
        return []
    }

    @Test func kickPulsesTheRingsByVelocity() {
        #expect(NoteMapping.effect(of: note(.drums, .hit(.kick), velocity: 1), bpm: 120) == .kick(1))
        #expect(NoteMapping.effect(of: note(.drums, .hit(.kick), velocity: 0), bpm: 120) == .kick(0.6))
        #expect(NoteMapping.effect(of: note(.drums, .hit(.kick), velocity: 0.5), bpm: 120) == .kick(0.8))
    }

    @Test func snaresAndClapsThrowThreeSparks() {
        #expect(NoteMapping.effect(of: note(.drums, .hit(.snare), velocity: 0.7), bpm: 120) == .sparks(count: 3, velocity: 0.7))
        #expect(NoteMapping.effect(of: note(.drums, .hit(.clap), velocity: 0.4), bpm: 120) == .sparks(count: 3, velocity: 0.4))
    }

    @Test func onlyLoudPercussionSparks() {
        #expect(NoteMapping.effect(of: note(.perc, .hit(.perc), velocity: 0.9), bpm: 120) == .sparks(count: 1, velocity: 0.9))
        #expect(NoteMapping.effect(of: note(.perc, .hit(.perc), velocity: 0.85), bpm: 120) == .none)
    }

    @Test(arguments: [TunnelHit.chh, .ohh, .tomLow, .tomMid, .tomHigh])
    func hatsAndTomsLeaveTheTunnelAlone(hit: TunnelHit) {
        #expect(NoteMapping.effect(of: note(.drums, .hit(hit)), bpm: 120) == .none)
    }

    @Test func chordsShowTheirTwoLowestNotes() {
        let spawned = blocks(NoteMapping.effect(of: note(.chords, .pitched([67, 57, 64, 60])), bpm: 120))
        let expected: [Float] = [57, 60].map { midi in (Float(midi - 30) / 60 * 2 - 1) * 2.4 }
        #expect(spawned.map(\.position.x) == expected)
    }

    @Test(arguments: [TunnelRole.bass, .arp, .lead, .vocal])
    func otherPartsShowOneNote(role: TunnelRole) {
        #expect(blocks(NoteMapping.effect(of: note(role, .pitched([40, 52, 64])), bpm: 120)).count == 1)
    }

    @Test func pitchRunsLeftToRightAcrossTheLaneAndIsClamped() {
        func x(_ midi: Int) -> Float { blocks(NoteMapping.effect(of: note(.bass, .pitched([midi])), bpm: 120))[0].position.x }
        #expect(x(30) == -2.4)
        #expect(x(60) == 0)
        #expect(x(90) == 2.4)
        #expect(x(10) == -2.6)
        #expect(x(127) == 2.6)
    }

    @Test func harmonyAndBassRideTheLaneWhileArpsAndMelodiesFloat() {
        let onLane = blocks(NoteMapping.effect(of: note(.bass, .pitched([45])), bpm: 120))[0]
        #expect(onLane.position.y == Layout.laneY + 0.08)
        #expect(onLane.scale.x == 1)
        #expect(onLane.position.z == Layout.spawnZ)

        let floating = blocks(NoteMapping.effect(of: note(.arp, .pitched([66])), bpm: 120))[0]
        // 66 mod 24 = 18: three-quarters of the way up the 1.8-unit band above the lane.
        #expect(abs(floating.position.y - (Layout.laneY + 0.6 + 1.35)) < 1e-5)
        #expect(floating.scale.x == 0.45)
    }

    @Test func durationStretchesTheBlockUpToThreeTimes() {
        func stretch(_ seconds: Double) -> Float {
            blocks(NoteMapping.effect(of: note(.lead, .pitched([70]), duration: seconds), bpm: 120))[0].scale.z
        }
        #expect(stretch(0) == 0.6)
        #expect(abs(stretch(0.5) - 1.4) < 1e-6)
        #expect(stretch(4) == 3)
    }

    @Test func tempoSetsTheSpeed() {
        func speed(_ bpm: Double) -> Float { blocks(NoteMapping.effect(of: note(.keys, .pitched([60])), bpm: bpm))[0].speed }
        #expect(speed(120) == 14)
        #expect(speed(170) == 18)
        #expect(speed(70) == 10)
    }

    @Test func colorIsTheRoleColorInLinearLightScaledByVelocity() {
        let soft = blocks(NoteMapping.effect(of: note(.drums, .pitched([60]), velocity: 0), bpm: 120))[0]
        #expect(soft.color == [0.55, 0.55, 0.55]) // drums are white
        let loud = blocks(NoteMapping.effect(of: note(.bass, .pitched([40]), velocity: 1), bpm: 120))[0]
        let bass = linearRGB(hex: 0x7FE8FF)
        #expect(loud.color == bass * 0.9)
    }

    @Test func srgbHexDecodesToLinear() {
        #expect(linearRGB(hex: 0xFFFFFF) == [1, 1, 1])
        #expect(linearRGB(hex: 0x000000) == [0, 0, 0])
        let mid = linearRGB(hex: 0x808080).x
        #expect(abs(mid - 0.2158605) < 1e-5)
    }

    @Test func everyRoleHasItsWebColor() {
        let expected: [TunnelRole: UInt32] = [
            .chords: 0xA8FFE0, .keys: 0xFFF3A8, .pad: 0xD6C8FF, .bass: 0x7FE8FF, .arp: 0xC9D4FF,
            .lead: 0xFFB36B, .vocal: 0xFFD2F0, .drums: 0xFFFFFF, .perc: 0xFFF0C0,
        ]
        for role in TunnelRole.allCases { #expect(NoteMapping.hex(for: role) == expected[role]) }
    }

    @Test func familiesMatchTheSchema() {
        #expect([TunnelRole.chords, .keys, .pad].allSatisfy { $0.family == .harmony })
        #expect([TunnelRole.lead, .vocal].allSatisfy { $0.family == .melody })
        #expect(TunnelRole.arp.family == .arp && TunnelRole.bass.family == .bass)
        #expect(TunnelRole.drums.family == .drums && TunnelRole.perc.family == .perc)
    }
}

/// The simulation turning those effects into instances.
struct SimulationTests {
    @Test func blocksFillTheRingBufferAndTheOldestIsReused() {
        var sim = TunnelSimulation(seed: 3)
        for i in 0..<(Layout.blockCapacity + 5) {
            sim.apply(TunnelNote(role: .bass, sound: .pitched([30 + i % 60]), velocity: 1, duration: 0.1, time: 0))
        }
        #expect(sim.blocks.count == Layout.blockCapacity)
        #expect(sim.blocks.allSatisfy { $0 != nil })
    }

    @Test func aBlockDiesAfterItsRunDownTheLane() {
        var sim = TunnelSimulation(seed: 3)
        sim.apply(TunnelNote(role: .bass, sound: .pitched([45]), velocity: 1, duration: 0.1, time: 0))
        // 14 units/s at 120 bpm; 85 units of lane: gone after a little over 6 s.
        for _ in 0..<(6 * 60) { sim.step(dt: 1.0 / 60) }
        #expect(sim.blocks.contains { $0 != nil })
        for _ in 0..<(1 * 60) { sim.step(dt: 1.0 / 60) }
        #expect(sim.blocks.allSatisfy { $0 == nil })
    }

    @Test func aKickTakesTheStrongestAndDecays() {
        var sim = TunnelSimulation(seed: 3)
        sim.apply(TunnelNote(role: .drums, sound: .hit(.kick), velocity: 1, duration: 0.1, time: 0))
        sim.apply(TunnelNote(role: .drums, sound: .hit(.kick), velocity: 0, duration: 0.1, time: 0))
        #expect(sim.kick == 1)
        sim.step(dt: 0.05)
        #expect(abs(sim.kick - Float(exp(-0.3))) < 1e-6)
    }

    @Test func sparksAppearOnTheSidesAndFallAway() {
        var sim = TunnelSimulation(seed: 3)
        sim.apply(TunnelNote(role: .drums, sound: .hit(.clap), velocity: 1, duration: 0.1, time: 0))
        let alive = sim.sparks.compactMap(\.self)
        #expect(alive.count == 3)
        #expect(alive.allSatisfy { abs($0.position.x) >= 2.4 && $0.position.z <= -6 })
        for _ in 0..<(10 * 60) { sim.step(dt: 1.0 / 60) }
        #expect(sim.sparks.allSatisfy { $0 == nil })
    }

    @Test func ringsWrapBackToTheFarEnd() {
        var sim = TunnelSimulation(seed: 3)
        for _ in 0..<(30 * 60) { sim.step(dt: 1.0 / 60) }
        #expect(sim.ringZ.allSatisfy { $0 <= 2 && $0 > 2 + Layout.far })
    }

    @Test func ringDepthRunsFromTheCameraToTheFarEnd() {
        #expect(TunnelSimulation.ringDepth(z: 1) == 0)
        #expect(TunnelSimulation.ringDepth(z: Layout.far / 2) == 0.5)
        #expect(TunnelSimulation.ringDepth(z: Layout.far * 2) == 1)
    }

    @Test func ringOpacityFadesWithDepthAndInAtTheEnds() {
        let sim = TunnelSimulation(seed: 3)
        #expect(sim.ringOpacity(depth: 0) == 0)
        #expect(abs(sim.ringOpacity(depth: 0.04) - 0.35 * 0.96) < 1e-5)
        #expect(abs(sim.ringOpacity(depth: 0.02) - 0.35 * 0.98 * 0.5) < 1e-5)
        #expect(sim.ringOpacity(depth: 1) == 0)
    }

    @Test func advanceTakesTempoEnergyAndNotesFromTheInput() {
        var sim = TunnelSimulation(seed: 3)
        let clap = TunnelNote(role: .drums, sound: .hit(.clap), velocity: 1, duration: 0.1, time: 0)
        sim.advance(taking: TunnelInput.Frame(notes: [clap], bpm: 140, energy: 1), dt: 1.0 / 60)
        #expect(sim.bpm == 140)
        #expect(sim.energyTarget == 1)
        #expect(abs(sim.energy - 0.15) < 1e-5)
        #expect(sim.sparks.compactMap(\.self).count == 3)
    }

    @Test func instancesHoldEveryRingTheHaloAndTheDrifters() {
        var sim = TunnelSimulation(seed: 3)
        sim.step(dt: 0.5)
        var scene = SceneInstances()
        sim.instances(into: &scene, aspect: 16 / 9, sceneSize: [1920, 1080])
        let visibleRings = sim.ringZ.filter { sim.ringOpacity(depth: TunnelSimulation.ringDepth(z: $0)) > 0.0005 }.count
        let dots = sim.drifters.filter { if case .dot = $0.look { true } else { false } }.count
        #expect(scene.rings.count == visibleRings + 1 + dots * 2)
        #expect(scene.solids.count == (Layout.drifterCount - dots) * 4)
        #expect(scene.sparks.isEmpty)
        #expect(scene.uniforms.sceneSize == [1920, 1080])
        #expect(scene.uniforms.bloomStrength == sim.bloomStrength)
        #expect(abs(scene.uniforms.aspect - 16 / 9) < 1e-6)
    }

    @Test func theSameSeedGivesTheSameTunnel() {
        var a = TunnelSimulation(seed: 9), b = TunnelSimulation(seed: 9)
        let clap = TunnelNote(role: .drums, sound: .hit(.clap), velocity: 1, duration: 0.1, time: 0)
        a.apply(clap)
        b.apply(clap)
        for _ in 0..<120 { a.step(dt: 1.0 / 60); b.step(dt: 1.0 / 60) }
        #expect(a.sparks.map { $0?.position } == b.sparks.map { $0?.position })
        #expect(a.drifters.map(\.position) == b.drifters.map(\.position))
    }
}
