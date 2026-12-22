// How a run was asked to start. The defaults are the app as people use it; the flags are for checking it
// without making a sound, opening the mic or touching the saved songs.
import Foundation

public struct LaunchOptions: Equatable, Sendable {
    public enum Mic: Equatable, Sendable {
        case system
        case none
        /// A recording, played as if into the mic.
        case file(URL)
    }

    /// `--silent`: run the sound engine, but send the speakers silence.
    public var isSilent = false
    /// `--no-mic`, or `--mic-file <path>`.
    public var mic = Mic.system
    /// `--data <folder>`: keep the songs there instead of in Application Support.
    public var dataFolder: URL?
    /// `--report <file>`: write what the app is doing there, as JSON, twice a second.
    public var report: URL?

    public init(_ arguments: [String] = []) {
        var rest = arguments[...]
        func path() -> URL? { rest.popFirst().map { URL(filePath: $0) } }
        while let argument = rest.popFirst() {
            switch argument {
            case "--silent": isSilent = true
            case "--no-mic": mic = .none
            case "--mic-file": if let file = path() { mic = .file(file) }
            case "--data": dataFolder = path()
            case "--report": report = path()
            default: break // AppKit's own arguments (-NSDocumentRevisionsDebugMode and the like)
            }
        }
    }
}
