// Songs kept on this Mac (src/app/library.ts). Every song is kept, named or not: the open one is saved as you
// go, so quitting or switching to another song never loses anything. A song nobody has named yet is a draft;
// naming it makes it a saved song. Old drafts beyond the newest few are let go. Everything read back is
// decoded and checked. Anything that doesn't fit isn't shown, but it's never thrown away either: a song this
// version can't read stays in the list as it was, and a list that can't be read at all is never written over.
//
// The stored values are the web app's localStorage values, key for key and byte-compatible JSON, so the songs
// saved in the browser can be brought over by writing them under the same keys (see importWebSongs).

import Foundation

/// Where the library keeps its two values: the songs, and which one is open. Takes the place of the web
/// app's localStorage.
public protocol KeyValueStore: AnyObject {
    /// The value under a key, or nil if there is none. Throws when there is one but it can't be read:
    /// StorageError.damaged when what's there isn't text at all.
    func value(forKey key: String) throws -> String?
    /// Stores a value. Throws StorageError.full when there's no room.
    func setValue(_ value: String, forKey key: String) throws
    /// Moves a value out from under its key, kept as it is, and says where it went (a path, say).
    func setAside(_ key: String) throws -> String
}

public enum StorageError: Error, Equatable {
    /// There's a value, but it isn't text.
    case damaged
    /// No room left to save.
    case full
    /// Saving failed some other way.
    case unavailable(String)
}

/// Keeps each value as a file in a folder: `<key>.json`, written atomically.
public final class JSONFileStore: KeyValueStore {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// The app's folder in Application Support: ~/Library/Application Support/Lumora.
    public static func applicationSupport(folder: String = "Lumora") throws -> JSONFileStore {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return JSONFileStore(directory: base.appending(path: folder, directoryHint: .isDirectory))
    }

    private func file(_ key: String) -> URL { directory.appending(path: "\(key).json", directoryHint: .notDirectory) }

    public func value(forKey key: String) throws -> String? {
        let data: Data
        do { data = try Data(contentsOf: file(key)) } catch CocoaError.fileReadNoSuchFile { return nil }
        guard let text = String(data: data, encoding: .utf8) else { throw StorageError.damaged }
        return text
    }

    public func setValue(_ value: String, forKey key: String) throws {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(value.utf8).write(to: file(key), options: .atomic)
        } catch CocoaError.fileWriteOutOfSpace {
            throw StorageError.full
        } catch let error as POSIXError where error.code == .ENOSPC {
            throw StorageError.full
        } catch {
            throw StorageError.unavailable(String(describing: error))
        }
    }

    /// Renames the file next to where it was: `<key> (unreadable <time>).json`.
    public func setAside(_ key: String) throws -> String {
        let time = Date().formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)", timeZone: .current, calendar: .init(identifier: .gregorian)))
        let aside = directory.appending(path: "\(key) (unreadable \(time)).json", directoryHint: .notDirectory)
        try FileManager.default.moveItem(at: file(key), to: aside) // throws rather than replace another
        return aside.path
    }
}

/// Keeps values in memory, for tests and previews.
public final class MemoryStore: KeyValueStore {
    public var data: [String: String]

    public init(_ data: [String: String] = [:]) {
        self.data = data
    }

    public func value(forKey key: String) throws -> String? { data[key] }
    public func setValue(_ value: String, forKey key: String) throws { data[key] = value }
    public func setAside(_ key: String) throws -> String {
        let aside = "\(key) (unreadable)"
        data[aside] = data.removeValue(forKey: key)
        return aside
    }
}

/// A kept song: the song, its takes, and how it's kept.
public struct StoredSong: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var draft: Bool
    public var savedAt: Double // ms since the epoch
    public var song: Song
    public var takes: [MelodyTake]

    public init(id: String, name: String, draft: Bool, savedAt: Double, song: Song, takes: [MelodyTake]) {
        self.id = id
        self.name = name
        self.draft = draft
        self.savedAt = savedAt
        self.song = song
        self.takes = takes
    }

    enum CodingKeys: String, CodingKey { case id, name, draft, savedAt, song, takes }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        guard !id.isEmpty else { throw invalid(c, .id, "an empty id") }
        name = try c.decodeString(forKey: .name, maxLength: songNameMax)
        guard !name.isEmpty else { throw invalid(c, .name, "an empty name") }
        draft = try c.decode(Bool.self, forKey: .draft)
        savedAt = try c.decode(Double.self, forKey: .savedAt)
        song = try c.decode(Song.self, forKey: .song)
        takes = try c.decode([MelodyTake].self, forKey: .takes)
    }
}

public enum SaveResult: Equatable, Sendable {
    case ok
    case failed(String)

    public var succeeded: Bool { self == .ok }
}

/// The list of songs as it's stored: the songs, newest first, and the entries that aren't songs this version can
/// read (one from a newer Lumora, say). Every entry is kept with its JSON, which is written back as it was unless
/// that song changes: so saving one song costs no more than that song, and leaves the rest alone, down to fields
/// this version doesn't know.
private struct Shelf {
    struct Entry {
        let song: StoredSong
        let json: String

        init(_ song: StoredSong) throws {
            self.song = song
            json = String(decoding: try JSONEncoder().encode(song), as: UTF8.self)
        }

        init(_ song: StoredSong, json: String) {
            self.song = song
            self.json = json
        }
    }

    private(set) var songs: [Entry] = []
    private(set) var unreadable: [String] = []

    init() {}

    /// Throws when the text isn't a list.
    init(reading text: String) throws {
        let decoder = JSONDecoder()
        var read: [Entry] = []
        for (entry, json) in try JSONValue.items(parsing: Data(text.utf8)) {
            if let song = try? decoder.decode(StoredSong.self, from: entry.data) { read.append(Entry(song, json: json)) } else { unreadable.append(json) }
        }
        replaceSongs(read)
    }

    mutating func replaceSongs(_ entries: [Entry]) { songs = stableSorted(entries) { -$0.song.savedAt } }

    var text: String { "[\((songs.map(\.json) + unreadable).joined(separator: ","))]" }
}

public final class SongLibrary {
    static let songsKey = "music-maker.songs"
    static let openKey = "music-maker.open" // id of the song that was open
    public static let maxDrafts = 20

    private let store: KeyValueStore
    /// The list as last read or written, and the bytes it stands for: good for as long as those are what's stored.
    private var known: (bytes: Data, shelf: Shelf)?

    public init(store: KeyValueStore) {
        self.store = store
    }

    /// The songs in a songs file's text, most recently changed first, for a tool that only reads. Entries this
    /// version can't read are skipped, as `list` skips them. Throws when the text isn't a list.
    public static func songs(inFile text: String) throws -> [StoredSong] { try Shelf(reading: text).songs.map(\.song) }

    /// Every kept song, most recently changed first.
    public func list() -> [StoredSong] { (try? shelf())?.songs.map(\.song) ?? [] }

    /// Looks the stored songs over, before anything is saved. Returns what the person should know, if some can't
    /// be read. A list that's damaged is moved aside, so songs can be kept again without writing over it.
    public func check() -> String? {
        if let moved = setDamagedListAside() { return moved }
        do {
            let lost = try shelf().unreadable.count
            guard lost > 0 else { return nil }
            return "\(lost == 1 ? "1 song" : "\(lost) songs") can't be read by this version of Lumora. \(lost == 1 ? "It's" : "They're") still kept, but not shown."
        } catch StorageError.damaged {
            return "Your saved songs can't be read or moved aside. Songs won't be kept until that's fixed."
        } catch {
            return "Your saved songs can't be opened. Songs won't be kept until that's fixed."
        }
    }

    /// Moves a list that's damaged out of the way, so songs can be kept again without writing over it. Returns what
    /// the person should know, or nil if it isn't damaged or can't be moved.
    func setDamagedListAside() -> String? {
        do {
            _ = try shelf()
            return nil
        } catch StorageError.damaged {
            guard let place = try? store.setAside(Self.songsKey) else { return nil }
            return "Your saved songs can't be read, so Lumora starts a new list. The old one is kept: \(place)"
        } catch {
            return nil
        }
    }

    public func get(_ id: String) -> StoredSong? { list().first { $0.id == id } }

    /// A kept song by name, ignoring case and surrounding spaces.
    public func find(named name: String) -> StoredSong? { list().first { sameName($0.name, name) } }

    /// What the AI is shown to save or open songs by voice: the open song's name and the kept songs' names,
    /// named songs first, at most libraryViewMax of them.
    public func view(current: String) -> LibraryView {
        let songs = list()
        let names = (songs.filter { !$0.draft } + songs.filter(\.draft)).map(\.name)
        return LibraryView(current: current, saved: Array(names.prefix(libraryViewMax)))
    }

    /// The song that was open last time, if it's still kept.
    public func open() -> StoredSong? {
        guard let text = try? store.value(forKey: Self.openKey), let id = try? JSONDecoder().decode(String.self, from: Data(text.utf8)) else { return nil }
        return get(id)
    }

    /// Keeps a song: adds it, or replaces the copy with the same id. Only the newest maxDrafts drafts are kept;
    /// named songs are kept until deleted. Never removes another song because of its name.
    public func put(_ entry: StoredSong) -> SaveResult {
        guard songName(entry.name) == entry.name else { return .failed("Give the song a name") }
        return change { songs in
            var drafts = entry.draft ? 1 : 0
            let others = songs.filter { other in
                guard other.song.id != entry.id else { return false }
                guard other.song.draft else { return true }
                drafts += 1
                return drafts <= Self.maxDrafts
            }
            return try [Shelf.Entry(entry)] + others
        }
    }

    /// Remembers which song is open, so the next launch opens it again.
    public func setOpen(_ id: String) -> SaveResult { write(Self.openKey, JSONValue.string(id).text) }

    public func delete(_ id: String) -> SaveResult { change { $0.filter { $0.song.id != id } } }

    /// Brings over the songs the web app kept: the value of its `music-maker.songs` localStorage key. Songs
    /// already here (same id) stay as they are; the rest are added. Returns how many were added.
    @discardableResult
    public func importWebSongs(_ json: String) -> Int {
        guard let web = try? Shelf(reading: json) else { return 0 }
        let kept = Set(list().map(\.id))
        let incoming = web.songs.filter { !kept.contains($0.song.id) }
        guard !incoming.isEmpty, change({ $0 + incoming }).succeeded else { return 0 }
        return incoming.count
    }

    /// What's stored. Empty when nothing has been yet; throws when something has but it can't be read
    /// (StorageError.damaged when it never will be).
    private func shelf() throws -> Shelf {
        guard let text = try store.value(forKey: Self.songsKey) else { return Shelf() }
        let bytes = Data(text.utf8)
        if let known, known.bytes == bytes { return known.shelf }
        do {
            let shelf = try Shelf(reading: text)
            known = (bytes, shelf)
            return shelf
        } catch {
            throw StorageError.damaged
        }
    }

    /// The one way the list is written, always from what's there: songs that can't be read are never written over.
    private func change(_ edit: ([Shelf.Entry]) throws -> [Shelf.Entry]) -> SaveResult {
        do {
            var shelf = try shelf()
            shelf.replaceSongs(try edit(shelf.songs))
            let text = shelf.text
            let result = write(Self.songsKey, text)
            if result.succeeded { known = (Data(text.utf8), shelf) }
            return result
        } catch {
            return .failed("Can't read the songs already kept")
        }
    }

    private func write(_ key: String, _ text: String) -> SaveResult {
        do {
            try store.setValue(text, forKey: key)
            return .ok
        } catch StorageError.full {
            return .failed("The disk is full")
        } catch {
            return .failed("Can't save songs on this Mac")
        }
    }
}

/// A name for a song nobody has named yet: "Draft · Dec 20, 2:14 PM".
public func draftName(at date: Date, locale: Locale = .current) -> String {
    let when = date.formatted(.dateTime.month(.abbreviated).day().hour().minute(.twoDigits).locale(locale))
    return "Draft · \(when)"
}

public func newSongId() -> String { UUID().uuidString.lowercased() }

private func sameName(_ a: String, _ b: String) -> Bool { JS.lowercase(JS.trim(a)) == JS.lowercase(JS.trim(b)) }
