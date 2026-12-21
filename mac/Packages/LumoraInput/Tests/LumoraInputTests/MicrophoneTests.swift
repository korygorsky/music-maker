// src/input/microphone.test.ts, ported: the same cases, against a fake driver in place of getUserMedia.
import Foundation
import LumoraCore
import Synchronization
import Testing
@testable import LumoraInput

@MainActor
final class FakeConnection: MicConnection {
    let deviceID: String
    var sampleRate = 48000.0
    var closed = false
    let deliver: @Sendable (MicSamples) -> Void
    let events: @MainActor (any MicConnection, MicEvent) -> Void

    init(deviceID: String, deliver: @escaping @Sendable (MicSamples) -> Void, events: @escaping @MainActor (any MicConnection, MicEvent) -> Void) {
        self.deviceID = deviceID
        self.deliver = deliver
        self.events = events
    }

    func close() { closed = true }
    func unplug() { events(self, .ended) }
    func restart(at rate: Double) {
        sampleRate = rate
        events(self, .restarted)
    }
    func send(_ samples: [Float], at time: Double = 0) { deliver(MicSamples(samples: samples, sampleRate: sampleRate, hostTime: time)) }
}

@MainActor
final class FakeMicDriver: MicDriver {
    var onDevicesChanged: (@MainActor () -> Void)?
    var devices = [MicInput(id: "built-in", label: "MacBook Pro Microphone"), MicInput(id: "usb", label: "USB Audio Interface")]
    var defaultName: String? = "MacBook Pro Microphone"
    var allowed = true
    var deny: MicError?
    var opened: [FakeConnection] = []
    /// Opens waiting for the test to let them through, in the order the test chooses.
    var manual = false
    var pending: [(id: String, resume: () -> Void)] = []

    func authorize() async -> Bool { allowed }

    func inputs() -> (defaultName: String?, devices: [MicInput]) { (defaultName, devices) }

    func open(_ id: String, deliver: @escaping @Sendable (MicSamples) -> Void,
              events: @escaping @MainActor (any MicConnection, MicEvent) -> Void) async throws -> any MicConnection {
        if let deny { throw deny }
        if id != defaultInputID, !devices.contains(where: { $0.id == id }) { throw MicError.inputGone }
        if manual {
            await withCheckedContinuation { (go: CheckedContinuation<Void, Never>) in pending.append((id, { go.resume() })) }
        }
        let connection = FakeConnection(deviceID: id, deliver: deliver, events: events)
        opened.append(connection)
        return connection
    }
}

/// Lets queued main-actor work run.
@MainActor
func settle() async {
    for _ in 0..<50 { await Task.yield() }
}

@MainActor
@Suite("Microphone (microphone.test.ts)")
struct MicrophoneTests {
    let driver = FakeMicDriver()
    let store = MemoryStore()

    /// Every status the mic reported. Holds the subscription, which ends when it's released.
    final class Seen {
        var all: [MicStatus] = []
        var subscription: MicSubscription?
    }

    func make(remembered: String? = nil) -> (Microphone, Seen) {
        if let remembered { store.data[Microphone.choiceKey] = remembered }
        let mic = Microphone(store: store, driver: driver)
        let seen = Seen()
        seen.subscription = mic.subscribe { [unowned seen] in seen.all.append($0) }
        return (mic, seen)
    }

    func openDevice(_ status: MicStatus?) -> String? {
        if case let .open(deviceID, _, _) = status?.state { return deviceID }
        return nil
    }

    @Test func listsTheSystemDefaultAsAChoiceAndOpensItByDefault() async throws {
        let (mic, seen) = make()
        try await mic.open()
        guard case let .open(deviceID, inputs, _) = seen.all.last?.state else { Issue.record("not open"); return }
        #expect(deviceID == defaultInputID)
        #expect(inputs.map(\.label) == ["System default: MacBook Pro Microphone", "MacBook Pro Microphone", "USB Audio Interface"])
    }

    @Test func switchesInputsStopsTheOldOneAndRemembersThePick() async throws {
        let (mic, seen) = make()
        try await mic.open()
        try await mic.use("usb")
        #expect(driver.opened[0].closed)
        #expect(!driver.opened[1].closed)
        #expect(store.data[Microphone.choiceKey] == "usb")
        #expect(openDevice(seen.all.last) == "usb")
    }

    @Test func opensTheInputPickedLastTime() async throws {
        let (mic, seen) = make(remembered: "usb")
        try await mic.open()
        #expect(openDevice(seen.all.last) == "usb")
    }

    @Test func opensPicksInTheOrderMadeSoTheLastOneEndsUpOpen() async throws {
        let (mic, seen) = make()
        driver.manual = true
        let first = Task { try await mic.use("built-in") }
        let second = Task { try await mic.use("usb") }
        await settle()
        #expect(driver.pending.map(\.id) == ["built-in"]) // the second waits its turn
        driver.pending.removeFirst().resume()
        try await first.value
        await settle()
        driver.pending.removeFirst().resume()
        try await second.value
        #expect(openDevice(seen.all.last) == "usb")
        #expect(driver.opened.first { $0.deviceID == "built-in" }!.closed)
    }

    @Test func keepsTheInputInUseAndSaysSoWhenASwitchFails() async throws {
        let (mic, seen) = make()
        try await mic.open()
        let before = seen.all.count
        driver.devices.removeAll { $0.id == "usb" }
        driver.deny = .failed("Device in use")
        await #expect(throws: MicError.failed("Device in use")) { try await mic.use("usb") }
        #expect(seen.all.count > before) // the menu hears the mic is unchanged
        #expect(openDevice(seen.all.last) == defaultInputID)
    }

    @Test func showsNoMicWhenTheInputIsUnpluggedAndNothingElseOpens() async throws {
        let (mic, seen) = make()
        try await mic.open()
        driver.deny = .noInput
        driver.opened[0].unplug()
        await settle()
        #expect(seen.all.last?.state == .blocked(.noInput))
    }

    @Test func fallsBackToTheDefaultWhenTheRememberedInputIsGoneOrTheOneInUseIsUnplugged() async throws {
        let (mic, seen) = make(remembered: "old-headset")
        try await mic.open()
        #expect(openDevice(seen.all.last) == defaultInputID)

        try await mic.use("usb")
        driver.opened.last!.unplug()
        await settle()
        #expect(openDevice(seen.all.last) == defaultInputID)
        #expect(driver.opened.count == 3)
    }

    @Test func fallsBackWhenTheInputInUseDisappearsFromTheList() async throws {
        let (mic, seen) = make()
        try await mic.use("usb")
        driver.devices.removeAll { $0.id == "usb" }
        driver.onDevicesChanged?()
        await settle()
        #expect(openDevice(seen.all.last) == defaultInputID)
        #expect(driver.opened[0].closed)
    }

    @Test func mutesBySilencingTheInputAlsoAcrossASwitch() async throws {
        let (mic, seen) = make()
        let heard = Mutex<[[Float]]>([])
        let listening = mic.listen { samples in heard.withLock { $0.append(samples.samples) } }
        try await mic.open()
        mic.setMuted(true)
        #expect(seen.all.last?.muted == true)
        driver.opened[0].send([0.5, -0.5])
        try await mic.use("usb")
        driver.opened[1].send([0.25])
        mic.setMuted(false)
        driver.opened[1].send([0.25])
        #expect(heard.withLock { $0 } == [[0, 0], [0], [0.25]])
        listening.cancel()
        driver.opened[1].send([0.1])
        #expect(heard.withLock { $0.count } == 3)
    }

    @Test func reportsWhyWhenTheMicWontOpen() async throws {
        let (mic, seen) = make()
        driver.allowed = false
        await #expect(throws: MicError.denied) { try await mic.open() }
        #expect(seen.all.last?.state == .blocked(.denied))
        // Allowed later (by a recording, say): the meter hears about it too.
        driver.allowed = true
        try await mic.open()
        #expect(openDevice(seen.all.last) == defaultInputID)
    }

    @Test func reportsANewSampleRateWhenTheInputRestarts() async throws {
        let (mic, seen) = make()
        try await mic.open()
        driver.opened[0].restart(at: 44100)
        guard case let .open(_, _, rate) = seen.all.last?.state else { Issue.record("not open"); return }
        #expect(rate == 44100)
    }

    @Test func stopsListeningAtOnceWhenCancelledOnTheMainThread() async throws {
        let (mic, _) = make()
        var calls = 0
        let sub = mic.subscribe { _ in calls += 1 }
        sub.cancel()
        mic.setMuted(true)
        #expect(calls == 1) // only the first, on subscribing
    }

    @Test func meterHearsTheLevel() async throws {
        let (mic, _) = make()
        var levels: [Double] = []
        let sub = mic.subscribeLevel { levels.append($0) }
        try await mic.open()
        driver.opened[0].send([Float](repeating: 0.1, count: 480))
        await settle()
        #expect(levels.count == 1)
        #expect(levels.first.map { $0 > 0.5 } == true)
        sub.cancel()
    }
}
