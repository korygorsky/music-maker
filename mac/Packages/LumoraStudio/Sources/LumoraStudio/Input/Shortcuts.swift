// The keyboard (the keydown handler in src/main.ts): which key does what, and when.

/// A key press, apart from AppKit so it can be tested.
public struct KeyPress: Equatable, Sendable {
    public enum Key: Equatable, Sendable {
        case space, enter, escape
        case character(Character)
    }

    public var key: Key
    public var shift: Bool
    /// Held down long enough to repeat.
    public var isRepeat: Bool

    public init(_ key: Key, shift: Bool = false, isRepeat: Bool = false) {
        self.key = key
        self.shift = shift
        self.isRepeat = isRepeat
    }
}

/// What the keys are going to when one is pressed.
public enum KeyboardFocus: Sendable {
    /// Nothing in particular: the shortcuts work.
    case stage
    /// The text box: letters are for typing.
    case textEntry
    /// A button or another control, reached with Tab: Space presses it.
    case control
    /// The songs panel, which has its own controls.
    case songsPanel
}

public enum Shortcut: Equatable, Sendable {
    case holdToTalk
    case focusTextEntry, leaveTextEntry
    case toggleMute, toggleListenMode
    case toggleOverlays, toggleFullScreen
    case togglePlaying, tapTempo
    case openSongs, closeSongs
    case sing, cancelTake
    /// A shortcut key repeating while held: nothing happens again.
    case held

    /// The shortcut for a key press; nil leaves the key to whatever has the focus.
    public init?(_ press: KeyPress, focus: KeyboardFocus) {
        switch (focus, press.key) {
        case (.textEntry, .escape): self = .leaveTextEntry
        case (.songsPanel, .escape): self = .closeSongs
        case (.textEntry, _), (.songsPanel, _), (.control, .space): return nil
        case (.stage, let key), (.control, let key):
            guard let shortcut = Self.onStage(key, shift: press.shift) else { return nil }
            self = press.isRepeat ? .held : shortcut
        }
    }

    private static func onStage(_ key: KeyPress.Key, shift: Bool) -> Shortcut? {
        switch key {
        case .space: .holdToTalk
        case .enter, .character("/"): .focusTextEntry
        case .escape: .cancelTake
        case .character("m"): shift ? .toggleMute : .toggleListenMode
        case .character("h"): .toggleOverlays
        case .character("f"): .toggleFullScreen
        case .character("p"): .togglePlaying
        case .character("t"): .tapTempo
        case .character("s"): .openSongs
        case .character("r"): .sing
        case .character: nil
        }
    }
}
