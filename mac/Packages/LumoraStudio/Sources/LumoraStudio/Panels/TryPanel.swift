// "Try a few", on screen: what is being tried, the versions by name, and which one is playing.
import LumoraCore
import Observation

@MainActor
@Observable
public final class TryPanel {
    public struct Choice: Identifiable, Equatable, Sendable {
        /// Its place among the versions, from 0.
        public let id: Int
        public let name: String
        public let isPlaying: Bool
    }

    /// What they are versions of ("bass lines"). Empty when nothing is being tried.
    public private(set) var title = ""
    public private(set) var choices: [Choice] = []
    public var isShown: Bool { !choices.isEmpty }

    func show(_ trying: Session.Trying?) {
        let next = trying?.audition.options.enumerated().map { Choice(id: $0.offset, name: $0.element.name, isPlaying: $0.offset == trying?.playing) } ?? []
        // Set on every change to the song: only a change redraws.
        if choices != next { choices = next }
        let title = trying?.audition.title ?? ""
        if self.title != title { self.title = title }
    }
}
