// The real microphone: Core Audio for the list of inputs, AVAudioEngine to open one. Raw input only: voice
// processing is never turned on (headphones are assumed, and it fails or hangs with a USB mic plus the built-in
// speakers).
@preconcurrency import AVFoundation
import CoreAudio

@MainActor
public final class SystemMicDriver: MicDriver {
    public var onDevicesChanged: (@MainActor () -> Void)?
    private var devicesListener: AudioObjectPropertyListenerBlock?

    public init() {
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.onDevicesChanged?() }
        }
        var address = AudioObjectPropertyAddress(selector: kAudioHardwarePropertyDevices)
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener) == noErr {
            devicesListener = listener
        }
    }

    isolated deinit {
        guard let devicesListener else { return }
        var address = AudioObjectPropertyAddress(selector: kAudioHardwarePropertyDevices)
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, devicesListener)
    }

    public func authorize() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        default: false
        }
    }

    public func inputs() -> (defaultName: String?, devices: [MicInput]) {
        let defaultName = CoreAudioDevice.defaultInput().flatMap(CoreAudioDevice.name)
        let devices = CoreAudioDevice.all().filter(CoreAudioDevice.hasInput).compactMap { id -> MicInput? in
            guard let uid = CoreAudioDevice.uid(id) else { return nil }
            return MicInput(id: uid, label: CoreAudioDevice.name(id) ?? "Microphone")
        }
        return (defaultName, devices)
    }

    public func open(_ id: String, deliver: @escaping @Sendable (MicSamples) -> Void,
                     events: @escaping @MainActor (any MicConnection, MicEvent) -> Void) async throws -> any MicConnection {
        let connection = SystemMicConnection(id: id, deliver: deliver, events: events)
        try connection.start()
        return connection
    }
}

/// One open input. Restarts itself when the hardware's format changes (a new sample rate, the default input
/// switched); says it ended when its device is gone.
@MainActor
final class SystemMicConnection: MicConnection {
    private let id: String
    private let deliver: @Sendable (MicSamples) -> Void
    private let events: @MainActor (any MicConnection, MicEvent) -> Void
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private(set) var sampleRate = 0.0
    private var closed = false

    init(id: String, deliver: @escaping @Sendable (MicSamples) -> Void, events: @escaping @MainActor (any MicConnection, MicEvent) -> Void) {
        self.id = id
        self.deliver = deliver
        self.events = events
    }

    func start() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if id != defaultInputID {
            guard let device = CoreAudioDevice.withUID(id), CoreAudioDevice.hasInput(device) else { throw MicError.inputGone }
            let status = input.withAudioUnit { unit -> OSStatus in
                guard let unit else { return kAudioUnitErr_Uninitialized }
                var deviceID = device
                return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                            &deviceID, UInt32(MemoryLayout<AudioDeviceID>.size))
            }
            guard status == noErr else { throw MicError.failed("Couldn't open that input (\(status))") }
        } else if CoreAudioDevice.defaultInput() == nil {
            throw MicError.noInput
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw MicError.noInput }
        let deliver = self.deliver
        let rate = format.sampleRate
        // About 10 ms a buffer: the tracker frames every 12 ms, and the meter wants to move smoothly.
        try input.installAudioTap(onBus: 0, bufferSize: AVAudioFrameCount(rate / 100), format: format) { buffer, time in
            let host = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime) : hostSeconds()
            deliver(MicSamples(samples: monoSamples(buffer), sampleRate: rate, hostTime: host))
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw MicError.failed(error.localizedDescription)
        }
        self.engine = engine
        sampleRate = rate
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.configurationChanged() }
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        stopEngine()
    }

    private func stopEngine() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    /// The hardware changed under the engine (which stops it): open the same input again, or report it gone.
    private func configurationChanged() {
        guard !closed else { return }
        stopEngine()
        do {
            try start()
            events(self, .restarted)
        } catch {
            closed = true
            events(self, .ended)
        }
    }
}

/// Core Audio's device properties, read the long way.
enum CoreAudioDevice {
    static func all() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(selector: kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func defaultInput() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(selector: kAudioHardwarePropertyDefaultInputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return nil }
        return id
    }

    static func withUID(_ uid: String) -> AudioDeviceID? { all().first { self.uid($0) == uid } }

    static func uid(_ id: AudioDeviceID) -> String? { string(id, kAudioDevicePropertyDeviceUID) }

    static func name(_ id: AudioDeviceID) -> String? { string(id, kAudioObjectPropertyName) }

    static func hasInput(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(selector: kAudioDevicePropertyStreamConfiguration, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return false }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.contains { $0.mNumberChannels > 0 }
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(selector: selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}

extension AudioObjectPropertyAddress {
    init(selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) {
        self.init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
}
