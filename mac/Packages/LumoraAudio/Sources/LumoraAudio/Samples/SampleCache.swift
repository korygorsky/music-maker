// Recorded instruments come from the same public sample libraries smplr uses (smpldsnds and the MIDI.js
// soundfonts). Each file is downloaded once and kept on disk, in place of the browser's Cache Storage.
import Foundation

/// Files from the sample libraries, downloaded once and kept in a folder.
public actor SampleCache {
    public typealias Fetch = @Sendable (URL) async throws -> Data

    public let directory: URL
    private let fetch: Fetch
    private var inFlight: [URL: Task<URL, Error>] = [:]

    /// The folder samples live in by default: Application Support, so they stay after the first download.
    public static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Lumora/Samples", directoryHint: .isDirectory)
    }

    public init(directory: URL = SampleCache.defaultDirectory, fetch: Fetch? = nil) {
        self.directory = directory
        self.fetch = fetch ?? SampleCache.download
    }

    /// The file on disk for `url`, downloading it the first time.
    public func file(for url: URL) async throws -> URL {
        let local = localURL(for: url)
        if FileManager.default.fileExists(atPath: local.path) { return local }
        if let task = inFlight[url] { return try await task.value }
        let fetch = self.fetch
        let task = Task<URL, Error> {
            let data = try await fetch(url)
            try FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: local, options: .atomic)
            return local
        }
        inFlight[url] = task
        defer { inFlight[url] = nil }
        return try await task.value
    }

    /// The contents of `url`, downloading it the first time.
    public func data(for url: URL) async throws -> Data {
        try Data(contentsOf: try await file(for: url))
    }

    /// Where `url` is kept: its host and path under the cache folder, so the layout is readable.
    public nonisolated func localURL(for url: URL) -> URL {
        let rest = url.path(percentEncoded: false).drop { $0 == "/" }
        var path = (url.host() ?? "local") + "/" + rest
        path = path.replacingOccurrences(of: "..", with: "_")
        return directory.appending(path: path, directoryHint: .notDirectory)
    }

    /// A folder inside the cache for files made from downloads (soundfont notes taken out of their .js).
    public nonisolated func derivedDirectory(for url: URL) -> URL {
        localURL(for: url).appendingPathExtension("d")
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    @Sendable static func download(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw SampleError.http(url, http.statusCode)
        }
        return data
    }
}

public enum SampleError: Error, CustomStringConvertible {
    case http(URL, Int)
    case unreadable(URL)
    case empty(String)

    public var description: String {
        switch self {
        case .http(let url, let code): "HTTP \(code) for \(url.absoluteString)"
        case .unreadable(let url): "couldn't decode \(url.lastPathComponent)"
        case .empty(let what): "no samples in \(what)"
        }
    }
}
