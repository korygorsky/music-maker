import AVFoundation
import LumoraAudio
import LumoraCore
import Testing
@testable import LumoraStudio

@MainActor
struct ExportTests {
    static func folder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "lumora-export-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    /// One bar of one chord, fast, with a few parts.
    static func short() -> Song {
        var song = applyOps(.empty(), feelings[1].ops, takes: []).song
        song.bpm = 180
        song.progression = [ChordSlot(chord: "Em", bars: 1)]
        return song
    }

    static func read(_ url: URL) throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return buffer
    }

    @Test func `the file is as long as the song and as loud as the mix`() async throws {
        // A short song, so the test isn't minutes of rendering: two sections of two bars, fast.
        var song = Self.short()
        song.form = SongForm(sections: [Section(name: "intro", bars: 2, silent: ["drums"]), Section(name: "chorus", bars: 2)], looping: 1)
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try await SongExport.export(song, takes: [], named: "Night Drive", into: folder, library: nil)
        #expect(url.lastPathComponent == "Night Drive.m4a" && url.deletingLastPathComponent().path == folder.path)

        let file = try Self.read(url)
        let mix = try await SongRender.render(song, library: nil)
        let seconds = Double(file.frameLength) / file.format.sampleRate
        // The song once through and its last notes ringing out; the encoder pads by a few hundredths of a second.
        #expect(abs(seconds - (songSeconds(song) + SongRender.tail)) < 0.15)
        #expect(abs(seconds - Double(mix.frameLength) / mix.format.sampleRate) < 0.1)
        #expect(file.format.channelCount == mix.format.channelCount && file.format.sampleRate == mix.format.sampleRate)
        let (fileLoudness, mixLoudness) = (try #require(MixMeter.measure(file).loudness), try #require(MixMeter.measure(mix).loudness))
        #expect(abs(fileLoudness - mixLoudness) < 0.5 && mixLoudness > -30)
    }

    @Test func `a loop goes round twice, a looped section is the whole song, and a file is never written over`() async throws {
        let loop = Self.short()
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try await SongExport.export(loop, takes: [], named: "a/b: c", into: folder, library: nil)
        let second = try await SongExport.export(loop, takes: [], named: "a/b: c", into: folder, library: nil)
        #expect(first.lastPathComponent == "a b  c.m4a" && second.lastPathComponent == "a b  c 2.m4a")
        #expect(SongExport.freeFile(named: ".hidden\nname", in: folder).lastPathComponent == "hidden name.m4a")
        #expect(SongExport.freeFile(named: String(repeating: "long ", count: 80), in: folder).lastPathComponent.utf8.count < 140)
        // A folder that can't be made is found out before any rendering.
        await #expect(throws: (any Error).self) { try await SongExport.export(loop, takes: [], named: "x", into: URL(filePath: "/dev/null/nope"), library: nil) }
        let file = try Self.read(first)
        #expect(abs(Double(file.frameLength) / file.format.sampleRate - (2 * songSeconds(loop) + SongRender.tail)) < 0.15)
        #expect(SongExport.freeFile(named: "  ", in: folder).lastPathComponent == "Lumora song.m4a")

        var silent = loop
        silent.tracks = silent.tracks.map { $0.with { $0.muted = true } }
        await #expect(throws: SongExport.Failure.nothingToExport) { try await SongExport.export(silent, takes: [], named: "x", into: folder, library: nil) }
        await #expect(throws: SongExport.Failure.nothingToExport) { try await SongExport.export(.empty(), takes: [], named: "x", into: folder, library: nil) }
    }

    @Test func `giving way while rendering changes no sample`() async throws {
        let song = Self.short()
        let (once, slowly) = (try await SongRender.render(song, library: nil), try await SongRender.render(song, library: nil, givingWay: true))
        #expect(once.frameLength == slowly.frameLength && once.frameLength > 48_000)
        for channel in 0..<2 {
            let (a, b) = (UnsafeBufferPointer(start: once.floatChannelData![channel], count: Int(once.frameLength)), UnsafeBufferPointer(start: slowly.floatChannelData![channel], count: Int(slowly.frameLength)))
            #expect(a.elementsEqual(b))
        }
    }

    @Test func `export it, said in the app, writes the file, says where, and leaves the song alone`() async throws {
        let rig = try Rig()
        defer { try? FileManager.default.removeItem(at: rig.exports) }
        var shown: [URL] = []
        rig.studio.onExport = { shown.append($0) }
        await rig.say("export it")
        #expect(rig.studio.status.answer?.text == "There's nothing to export yet" && rig.studio.lastExport == nil)

        await rig.say("give me some disco drums and a bass line")
        await rig.say("200 bpm")
        let before = rig.studio.session.song
        await rig.say("Export it.")
        // The file is made alongside: another sentence is heard meanwhile, and a second file waits its turn.
        #expect(rig.studio.status.answer?.text == "Making the file")
        await rig.say("export it")
        #expect(rig.studio.status.answer?.text == "Still making the last file")
        await rig.settle { rig.studio.lastExport != nil }
        let url = try #require(rig.studio.lastExport)
        #expect(shown == [url] && FileManager.default.fileExists(atPath: url.path) && url.pathExtension == "m4a")
        #expect(rig.studio.status.answer?.text == "Saved “\(url.lastPathComponent)” in \(rig.exports.lastPathComponent)")
        #expect(rig.studio.session.song == before && rig.studio.isPlaying)
        #expect(rig.studio.stream.entries.contains { $0.event == "export.done" })
        #expect(try Self.read(url).frameLength > 48_000)
        // Claude wasn't asked, and it isn't a change to take back.
        #expect(rig.studio.session.changes.count == 2 && shown.count == 1)
    }
}
