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

    /// A flag came without its path. Going on regardless could open the real mic or the real songs.
    public struct MissingPath: Error, Equatable, CustomStringConvertible {
        public let flag: String
        public var description: String { "\(flag) needs a path after it" }
    }

    public init(_ arguments: [String] = []) throws(MissingPath) {
        var rest = arguments[...]
        func path(for flag: String) throws(MissingPath) -> URL {
            guard let value = rest.popFirst(), !value.hasPrefix("--") else { throw MissingPath(flag: flag) }
            return URL(filePath: value)
        }
        while let argument = rest.popFirst() {
            switch argument {
            case "--silent": isSilent = true
            case "--no-mic": mic = .none
            case "--mic-file": mic = .file(try path(for: argument))
            case "--data": dataFolder = try path(for: argument)
            case "--report": report = try path(for: argument)
            default: break // AppKit's own arguments (-NSDocumentRevisionsDebugMode and the like)
            }
        }
    }
}
