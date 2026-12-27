import AVFoundation
import LumoraAudio
import LumoraCore

/// The song as an audio file: what the app plays, start to finish, to keep or to send to someone.
@MainActor
public enum SongExport {
    public nonisolated enum Failure: Error, Equatable {
        /// There are no parts: a file of silence is no use to anyone.
        case nothingToExport
    }

    /// Renders the whole song as the app mixes it and writes it as an AAC `.m4a` in `folder`, named after the
    /// song. A file already there is never written over: the new one is "Name 2.m4a".
    /// - Returns: where it was written.
    public static func export(
        _ song: Song, takes: [MelodyTake], named name: String, into folder: URL, library: SampleLibrary?
    ) async throws -> URL {
        guard song.hasSomethingToHear else { throw Failure.nothingToExport }
        // Before the rendering, so a folder that can't be made is found out at once.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let audio = try await SongRender.render(song, takes: takes, library: library, givingWay: true)
        let url = freeFile(named: name, in: folder)
        do { try write(audio, to: url) } catch {
            try? FileManager.default.removeItem(at: url) // half a file is worse than none
            throw error
        }
        return url
    }

    /// AAC at a rate nobody will hear, in the container Messages, Mail and every phone open.
    static func write(_ audio: AVAudioPCMBuffer, to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: audio.format.sampleRate,
            AVNumberOfChannelsKey: audio.format.channelCount,
            AVEncoderBitRateKey: 256_000,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: audio.format.commonFormat, interleaved: audio.format.isInterleaved)
        try file.write(from: audio)
        file.close() // whole, before anyone is told it's there
    }

    /// "Rainy Sunday.m4a", or "Rainy Sunday 2.m4a" when that's taken. A name is made safe for a file: no slashes
    /// colons or line breaks, not too long for a file name, and never empty.
    static func freeFile(named name: String, in folder: URL) -> URL {
        let unsafe = CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines)
        let safe = String(name.components(separatedBy: unsafe).joined(separator: " ").prefix(120))
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
        let base = safe.isEmpty ? "Lumora song" : safe
        var n = 1
        while true {
            let url = folder.appending(path: n == 1 ? "\(base).m4a" : "\(base) \(n).m4a", directoryHint: .notDirectory)
            if !FileManager.default.fileExists(atPath: url.path) { return url }
            n += 1
        }
    }
}
