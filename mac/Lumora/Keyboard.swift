// The plain-key shortcuts: hears keys before the window's views do and carries out the ones that mean something
// where the focus is (LumoraStudio's `Shortcut` decides). Everything else goes on as usual.
import AppKit
import LumoraStudio
import Observation

@MainActor
@Observable
final class Keyboard {
    /// Goes up when a shortcut asks for the text box; the box takes the focus.
    private(set) var textEntryRequests = 0

    @ObservationIgnored private let studio: Studio
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var monitor: Any?

    init(studio: Studio) { self.studio = studio }

    func listen(in window: NSWindow) {
        self.window = window
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            // Local monitors are called on the main thread, before the event is sent to the window.
            nonisolated(unsafe) let event = event
            return MainActor.assumeIsolated { self?.handle(event) ?? true } ? event : nil
        }
    }

    /// Takes the keyboard back from the text box, or a button; true when one of them had it.
    @discardableResult
    func leaveFocus() -> Bool {
        let hadIt = focus == .textEntry || focus == .control
        window?.makeFirstResponder(nil)
        return hadIt
    }

    private var focus: KeyboardFocus {
        if studio.songs.isOpen { return .songsPanel }
        return switch window?.firstResponder {
        case nil, is NSWindow: .stage
        case is NSText: .textEntry
        // Only Tab gets here, with Keyboard Navigation on in System Settings: a click doesn't leave a button focused.
        default: .control
        }
    }

    /// Returns whether the event should go on to the window. Keys for a sheet or a menu aren't ours.
    private func handle(_ event: NSEvent) -> Bool {
        let key = KeyPress.Key(event)
        if event.type == .keyUp {
            // Wherever the focus went and whatever else is held down meanwhile, letting go of Space ends the talking.
            if key == .space { studio.holdToTalk(false) }
            return true
        }
        guard let key, event.window === window, event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return true }
        let press = KeyPress(key, shift: event.modifierFlags.contains(.shift), isRepeat: event.isARepeat)
        guard let shortcut = Shortcut(press, focus: focus) else { return true }
        perform(shortcut, at: event.timestamp)
        return false
    }

    private func perform(_ shortcut: Shortcut, at time: TimeInterval) {
        switch shortcut {
        case .holdToTalk: studio.holdToTalk(true)
        case .focusTextEntry: textEntryRequests += 1
        case .leaveTextEntry: leaveFocus()
        case .toggleMute: studio.toggleMicMute()
        case .toggleListenMode: studio.toggleListenMode()
        case .toggleOverlays: studio.toggleOverlays()
        case .toggleFullScreen: window?.toggleFullScreen(nil)
        case .togglePlaying: studio.togglePlaying()
        case .tapTempo: studio.tapTempo(at: time)
        case .openSongs: studio.songs.open()
        case .closeSongs: studio.songs.close()
        case .sing: studio.sing()
        case .cancelTake:
            // With no take to drop, Escape gives a button's Space back to talking, then leaves full screen, as it
            // does in a browser.
            if studio.cancelTake() { break }
            if focus == .control { leaveFocus() }
            else if let window, window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        case .held: break
        }
    }
}

private extension KeyPress.Key {
    /// By position for the keys without a letter, by letter for the rest (so they follow the keyboard layout).
    init?(_ event: NSEvent) {
        switch event.keyCode {
        case 49: self = .space
        case 36, 76: self = .enter
        case 53: self = .escape
        default:
            guard let letter = event.charactersIgnoringModifiers?.lowercased().first else { return nil }
            self = .character(letter)
        }
    }
}
