// The engine as the melody recorder's clock.
import LumoraAudio
import LumoraInput

extension AudioEngine: @retroactive BarClock {
    /// The singer sings to what they hear, which left the audio clock this long ago, plus 10 ms for the mic
    /// (as the web app allowed).
    public var singerLatency: Double { masterLatency + outputLatency + 0.01 }

    public func clockTime(hostSeconds host: Double) -> Double {
        // Before the device has stamped a buffer (and offline) there's only `now` to go by.
        clockTime(atHost: host) ?? now - (hostSeconds() - host)
    }
}
