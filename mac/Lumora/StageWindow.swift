// The app's one window: the tunnel edge to edge, under a clear title bar.
import AppKit
import SwiftUI

enum StageWindow {
    @MainActor
    static func make(_ content: some View) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.title = "Lumora"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(Theme.backdrop)
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 900, height: 600)
        let host = NSHostingView(rootView: content)
        host.sizingOptions = [] // the window decides the size, not the views
        window.contentView = host
        window.center()
        window.setFrameAutosaveName("Stage")
        return window
    }
}
