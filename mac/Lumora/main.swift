// AppKit owns the app and its window, not SwiftUI's App: launched while another app is in front, SwiftUI may
// never create its window (the bug the web spike hit). The views inside are SwiftUI.
import AppKit
import LumoraStudio

let app = NSApplication.shared
let delegate = AppDelegate(options: LaunchOptions(Array(CommandLine.arguments.dropFirst())))
app.delegate = delegate
app.setActivationPolicy(.regular)
app.mainMenu = AppMenu.make()
app.run()
