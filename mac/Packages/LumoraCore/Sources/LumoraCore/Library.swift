// Songs kept on this Mac (src/app/library.ts). Every song is kept, named or not: the open one is saved as you
// go, so quitting or switching to another song never loses anything. A song nobody has named yet is a draft;
// naming it makes it a saved song. Old drafts beyond the newest few are let go. Everything read back is
// decoded and checked; anything that doesn't fit is skipped, not trusted.
//
// The stored values are the web app's localStorage values, key for key and byte-compatible JSON, so the songs
// saved in the browser can be brought over by writing them under the same keys (see importWebSongs).

import Foundation

/// Where the library keeps its two values: the songs, and which one is open. Takes the place of the web
/// app's localStorage.
public protocol KeyValueStore: AnyObject {
    /// The value under a key, or nil if there is none. Throws when the store can't be read.
    func value(forKey key: String) throws -> String?
    /// Stores a value. Throws StorageError.full when there's no room.
    func setValue(_ value: String, forKey key: String) throws
}

public enum StorageError: Error, Equatable {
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
        do {
            return try String(contentsOf: file(key), encoding: .utf8)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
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
}

/// Keeps values in memory, for tests and previews.
public final class MemoryStore: KeyValueStore {
    public var data: [String: String]

    public init(_ data: [String: String] = [:]) {
        self.data = data
    }

    public func value(forKey key: String) throws -> String? { data[key] }
    public func setValue(_ value: String, forKey key: String) throws { data[key] = value }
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

/// Decodes what it can and remembers what it couldn't, so one bad entry doesn't lose the others.
private struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

public final class SongLibrary {
    static let songsKey = "music-maker.songs"
    static let openKey = "music-maker.open" // id of the song that was open
    public static let maxDrafts = 20

    private let store: KeyValueStore

    public init(store: KeyValueStore) {
        self.store = store
    }

    /// Every kept song, most recently changed first.
    public func list() -> [StoredSong] {
        guard let data = read(Self.songsKey), let entries = try? JSONDecoder().decode([Lenient<StoredSong>].self, from: data) else { return [] }
        return stableSorted(entries.compactMap(\.value)) { -$0.savedAt }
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
        guard let data = read(Self.openKey), let id = try? JSONDecoder().decode(String.self, from: data) else { return nil }
        return get(id)
    }

    /// Keeps a song: adds it, or replaces the copy with the same id. Only the newest maxDrafts drafts are kept;
    /// named songs are kept until deleted. Never removes another song because of its name.
    public func put(_ entry: StoredSong) -> SaveResult {
        guard songName(entry.name) == entry.name else { return .failed("Give the song a name") }
        let others = list().filter { $0.id != entry.id }
        var drafts = entry.draft ? 1 : 0
        let pruned = others.filter { s in
            guard s.draft else { return true }
            drafts += 1
            return drafts <= Self.maxDrafts
        }
        return write(Self.songsKey, [entry] + pruned)
    }

    /// Remembers which song is open, so the next launch opens it again.
    public func setOpen(_ id: String) -> SaveResult { write(Self.openKey, id) }

    public func delete(_ id: String) -> SaveResult { write(Self.songsKey, list().filter { $0.id != id }) }

    /// Brings over the songs the web app kept: the value of its `music-maker.songs` localStorage key. Songs
    /// already here (same id) stay as they are; the rest are added. Returns how many were added.
    @discardableResult
    public func importWebSongs(_ json: String) -> Int {
        guard let entries = try? JSONDecoder().decode([Lenient<StoredSong>].self, from: Data(json.utf8)) else { return 0 }
        let kept = Set(list().map(\.id))
        let incoming = entries.compactMap(\.value).filter { !kept.contains($0.id) }
        guard !incoming.isEmpty, write(Self.songsKey, list() + incoming).succeeded else { return 0 }
        return incoming.count
    }

    private func read(_ key: String) -> Data? {
        // Unreadable values, or a store that can't be read, count as empty.
        guard let text = try? store.value(forKey: key) else { return nil }
        return Data(text.utf8)
    }

    private func write(_ key: String, _ value: some Encodable) -> SaveResult {
        do {
            let data = try JSONEncoder().encode(value)
            try store.setValue(String(decoding: data, as: UTF8.self), forKey: key)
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
