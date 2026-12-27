// The app's life: builds the studio, opens the window, and saves the song before it could be lost.
import AppKit
import LumoraAudio
import LumoraCore
import LumoraInput
import LumoraStudio
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let options: LaunchOptions
    private var studio: Studio?
    private var window: NSWindow?
    private var keyboard: Keyboard?
    private var report: Report?

    init(options: LaunchOptions) { self.options = options }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let studio = Studio(try parts())
            // Show the file, unless nobody is watching this run.
            if !options.isSilent { studio.onExport = { NSWorkspace.shared.activateFileViewerSelecting([$0]) } }
            let keyboard = Keyboard(studio: studio)
            let report = options.report.map { Report(studio: studio, file: $0) }
            let window = StageWindow.make(StageView(studio: studio, keyboard: keyboard, onStats: { report?.stats = $0 }))
            (self.studio, self.keyboard, self.report, self.window) = (studio, keyboard, report, window)
            keyboard.listen(in: window)
            report?.start(window: window)
            // In front even when another app was, and on screen even if macOS won't make this app the active one.
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            window.makeFirstResponder(nil) // or the text box takes the keys the shortcuts need
            NSApp.activate()
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Lumora can't start"
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    private func parts() throws -> Studio.Parts {
        let store = try options.dataFolder.map(JSONFileStore.init(directory:)) ?? .applicationSupport()
        let microphone: MicDriver = switch options.mic {
        case .system: SystemMicDriver()
        case .none: NoMicDriver()
        case .file(let file): try FileMicDriver(file: file)
        }
        // A run with its own data folder keeps its files there too; otherwise Music, where songs are looked for.
        // No Music folder is no reason not to start: asking for a file then says there's nowhere to put it.
        let exports = options.dataFolder?.appending(path: "Exports", directoryHint: .isDirectory)
            ?? (try? FileManager.default.url(for: .musicDirectory, in: .userDomainMask, appropriateFor: nil, create: true))?.appending(path: "Lumora", directoryHint: .isDirectory)
        return Studio.Parts(
            store: store,
            engine: try AudioEngine(silent: options.isSilent),
            microphone: microphone,
            recognizer: { mic in AnalyzerRecognizer { MicrophoneSpeechAudio(microphone: mic) } },
            claude: claudeTransport(clientID: Bundle.main.object(forInfoDictionaryKey: "LumoraClaudeClientID") as? String ?? ""),
            exports: exports
        )
    }

    func applicationDidResignActive(_ notification: Notification) {
        studio?.saveNow()
        studio?.holdToTalk(false) // Space may be let go while another app has the keyboard
    }

    /// Quitting saves the song; if that fails, its latest changes would be gone, so the person decides.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let problem = studio?.saveNow() else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Quit without saving?"
        alert.informativeText = "\(problem). If you quit now, its latest changes are lost."
        alert.addButton(withTitle: "Keep Lumora Open")
        alert.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateNow }
        window?.makeKeyAndOrderFront(nil) // closing the window may be what asked to quit
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) { studio?.saveNow() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}
