// AppKit owns the app and its window, not SwiftUI's App: launched while another app is in front, SwiftUI may
// never create its window (the bug the web spike hit). The views inside are SwiftUI.
import AppKit
import LumoraStudio

let options: LaunchOptions
do { options = try LaunchOptions(Array(CommandLine.arguments.dropFirst())) } catch {
    FileHandle.standardError.write(Data("Lumora: \(error)\n".utf8))
    exit(64) // EX_USAGE
}

let app = NSApplication.shared
let delegate = AppDelegate(options: options)
app.delegate = delegate
app.setActivationPolicy(.regular)
app.mainMenu = AppMenu.make()
app.run()
