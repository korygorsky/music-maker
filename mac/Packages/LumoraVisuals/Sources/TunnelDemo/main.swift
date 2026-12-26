// The tunnel with a synthetic disco loop, no audio engine needed.
//
//   swift run TunnelDemo                       a window with the loop playing (stats in the corner)
//   swift run TunnelDemo --stats --fill        fill the screen and print frame stats and CPU use each second
//   swift run TunnelDemo --quit-after 20       quit after 20 seconds
//   swift run TunnelDemo --stats --pause-test  minimize the window from 8 s to 14 s; drawing should stop
//   swift run TunnelDemo --capture DIR [--size 1920x1080] [--stills 2.5,5.25] [--clip 8] [--say "sentence"]...
//                                              render stills (and an 8 s clip) offscreen into DIR, then exit;
//                                              with --say, of the song those sentences make, on the highway;
//                                              --then "sentence" [--landing 12] shows that change waiting for
//                                              a bar line; --sing draws a sung line's trail; --stage is
//                                              the stage look
import Foundation

func value(after flag: String) -> String? {
    let arguments = CommandLine.arguments
    guard let i = arguments.firstIndex(of: flag), arguments.index(after: i) < arguments.endIndex else { return nil }
    return arguments[arguments.index(after: i)]
}

if let directory = value(after: "--capture") {
    var capture = Capture(directory: URL(filePath: directory))
    if let size = value(after: "--size")?.split(separator: "x").compactMap({ Int($0) }), size.count == 2 {
        capture.width = size[0]
        capture.height = size[1]
    }
    if let stills = value(after: "--stills") {
        capture.stills = stills.split(separator: ",").compactMap { Double($0) }
    }
    capture.sentences = zip(CommandLine.arguments, CommandLine.arguments.dropFirst()).filter { $0.0 == "--say" }.map(\.1)
    capture.then = zip(CommandLine.arguments, CommandLine.arguments.dropFirst()).filter { $0.0 == "--then" }.map(\.1)
    if let landing = value(after: "--landing").flatMap({ Int($0) }) { capture.landing = landing }
    capture.sings = CommandLine.arguments.contains("--sing")
    capture.isStage = CommandLine.arguments.contains("--stage")
    if let clip = value(after: "--clip").flatMap(Double.init) {
        capture.clipSeconds = clip
    }
    // Not a top-level `await`: that would make this whole file async and leave the app below unable to run
    // its main queue.
    Task {
        do {
            try await capture.run()
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("capture failed: \(error)\n".utf8))
            exit(1)
        }
    }
    dispatchMain()
}

let flags = Set(CommandLine.arguments.dropFirst())
DemoApp.run(DemoOptions(
    printStats: flags.contains("--stats"),
    quitAfter: value(after: "--quit-after").flatMap(Double.init),
    fillScreen: flags.contains("--fill"),
    pauseTest: flags.contains("--pause-test")
))
