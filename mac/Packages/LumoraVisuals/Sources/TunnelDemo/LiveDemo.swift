import AppKit
import Darwin
import Dispatch
import LumoraVisuals
import QuartzCore
import SwiftUI

/// Plays the disco loop into a `TunnelInput` in real time from a background queue, posting each step about
/// 100 ms early with its host time, the way the audio engine will.
final class LiveFeeder: Sendable {
    private let timer: DispatchSourceTimer
    private static let lookAhead: Double = 0.1

    init(input: TunnelInput) {
        let queue = DispatchQueue(label: "disco-loop", qos: .userInteractive)
        timer = DispatchSource.makeTimerSource(queue: queue)
        let start = CACurrentMediaTime() + 0.2
        nonisolated(unsafe) var nextStep = 0
        input.setTempo(DiscoLoop.bpm)
        timer.setEventHandler {
            let horizon = CACurrentMediaTime() + Self.lookAhead
            while start + Double(nextStep) * DiscoLoop.stepSeconds <= horizon {
                let time = start + Double(nextStep) * DiscoLoop.stepSeconds
                for note in DiscoLoop.notes(atStep: nextStep, time: time) { input.play(note) }
                input.setEnergy(DiscoLoop.energy(atStep: nextStep))
                nextStep += 1
            }
        }
        timer.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(5))
        timer.resume()
    }

    deinit {
        timer.cancel()
    }
}

struct DemoOptions {
    var printStats = false
    var quitAfter: Double?
    var fillScreen = false
    /// Minimize the window for a while partway through, to show drawing stops (CPU and GPU go idle).
    var pauseTest = false
}

/// A window with the tunnel and the loop playing into it.
///
/// The window is made with AppKit rather than a SwiftUI `WindowGroup`: launched from a terminal while another app
/// is in front, SwiftUI may never create its window (the same launch bug the shell spike hit). The tunnel inside
/// is still the SwiftUI `TunnelView`, hosted.
@MainActor
final class DemoApp: NSObject, NSApplicationDelegate {
    nonisolated(unsafe) static var options = DemoOptions()
    private let input = TunnelInput()
    private var feeder: LiveFeeder?
    private var window: NSWindow?

    static func main() {
        let app = NSApplication.shared
        let delegate = DemoApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let options = Self.options
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let frame = options.fillScreen
            ? screen.visibleFrame
            : NSRect(x: screen.visibleFrame.midX - 640, y: screen.visibleFrame.midY - 360, width: 1280, height: 720)
        let window = NSWindow(
            contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered,
            defer: false
        )
        window.title = "Lumora tunnel"
        window.contentView = NSHostingView(rootView: DemoView(input: input, printStats: options.printStats))
        window.isReleasedWhenClosed = false
        if options.fillScreen {
            // From a terminal the app can't take focus, so its window would open behind others, fully covered,
            // and the view would rightly stay paused. For measuring, float it on top.
            window.level = .floating
        }
        window.orderFrontRegardless()
        NSApplication.shared.activate()
        self.window = window
        feeder = LiveFeeder(input: input)

        if let seconds = options.quitAfter {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { NSApplication.shared.terminate(nil) }
        }
        if options.printStats {
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                MainActor.assumeIsolated {
                    let state = window.isMiniaturized
                        ? "minimized" : (window.occlusionState.contains(.visible) ? "visible" : "covered")
                    print("\(ProcessCPU.shared.sample()), window \(state)")
                }
            }
        }
        if options.pauseTest {
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                print("-- minimizing")
                window.miniaturize(nil)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 14) {
                print("-- restoring")
                window.deminiaturize(nil)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

private struct DemoView: View {
    let input: TunnelInput
    let printStats: Bool
    @State private var stats: TunnelStats?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            TunnelView(input: input) { stats in
                self.stats = stats
                if printStats { print(stats) }
            }
            if let stats {
                Text(stats.description)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(8)
            }
        }
        .frame(minWidth: 480, minHeight: 270)
    }
}

/// The process's CPU use since the last sample, as a share of one core.
@MainActor
final class ProcessCPU {
    static let shared = ProcessCPU()
    private var lastCPU = ProcessCPU.cpuSeconds()
    private var lastWall = CACurrentMediaTime()

    func sample() -> String {
        let cpu = Self.cpuSeconds()
        let wall = CACurrentMediaTime()
        defer { lastCPU = cpu; lastWall = wall }
        return String(format: "process cpu %.1f%% of a core", (cpu - lastCPU) / max(wall - lastWall, 0.001) * 100)
    }

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }
}
