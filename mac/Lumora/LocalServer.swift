// Serves the web app built into the bundle (Resources/web, from `npm run build`) at http://127.0.0.1:<port>/.
// A custom URL scheme (lumora://) loads the page but WebKit never starts its audio there, even after a click;
// on loopback it behaves exactly like the dev server (a secure context, audio, Cache Storage). Only this Mac
// can connect, and it serves nothing but the app's own static files.
import Foundation
import Network
import UniformTypeIdentifiers

final class LocalServer: @unchecked Sendable {
    /// Fixed, so the page's origin (and with it localStorage, where songs are kept) is the same every launch.
    static let preferredPort: UInt16 = 47615

    private let root = Bundle.main.resourceURL!.appendingPathComponent("web", isDirectory: true).standardizedFileURL
    private let queue = DispatchQueue(label: "lumora.local-server")
    private var listener: NWListener?

    /// Starts listening and returns the address to load.
    func start() async throws -> URL {
        do {
            return try await listen(on: Self.preferredPort)
        } catch {
            return try await listen(on: 0) // taken: any free port (songs saved under the other port won't show)
        }
    }

    private func listen(on port: UInt16) async throws -> URL {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
        return try await withCheckedThrowingContinuation { continuation in
            nonisolated(unsafe) var resumed = false
            listener.stateUpdateHandler = { state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    continuation.resume(returning: URL(string: "http://127.0.0.1:\(listener.port?.rawValue ?? port)/")!)
                case let .failed(error), let .waiting(error):
                    resumed = true
                    listener.cancel()
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, _, _ in
            guard let self, let data, let request = String(data: data, encoding: .utf8) else { return connection.cancel() }
            let response = self.respond(to: request)
            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private func respond(to request: String) -> Data {
        let parts = request.prefix(while: { $0 != "\r" }).split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET" || parts[0] == "HEAD" else { return Self.status(405, "Method Not Allowed") }
        var path = String(parts[1].prefix(while: { $0 != "?" && $0 != "#" })).removingPercentEncoding ?? "/"
        if path.hasSuffix("/") { path += "index.html" }
        let file = root.appendingPathComponent(String(path.dropFirst())).standardizedFileURL
        guard file.path.hasPrefix(root.path + "/"), let body = try? Data(contentsOf: file) else { return Self.status(404, "Not Found") }
        let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let head = "HTTP/1.1 200 OK\r\nContent-Type: \(mime)\r\nContent-Length: \(body.count)\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + (parts[0] == "HEAD" ? Data() : body)
    }

    private static func status(_ code: Int, _ text: String) -> Data {
        Data("HTTP/1.1 \(code) \(text)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
    }
}
