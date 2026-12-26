import Foundation
import Network
import Synchronization

/// A stand-in for the Claude API on 127.0.0.1: it records each request body and answers with a canned
/// streamed message, so ClaudeTransport can be tested through the real package and URLSession, with no network.
final class StubAPI: Sendable {
    private let listener: NWListener
    private final class Bodies: Sendable { let list = Mutex<[Data]>([]) }
    private let bodies: Bodies
    let port: UInt16

    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }
    var requests: [Data] { bodies.list.withLock { $0 } }

    /// `status` and `response` are what every request gets back.
    init(status: Int = 200, response: Data) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let bodies = Bodies()
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            Self.readRequest(connection, Data()) { body in
                guard let body else { return connection.cancel() }
                bodies.list.withLock { $0.append(body) }
                let type = status == 200 ? "text/event-stream" : "application/json"
                var reply = Data("HTTP/1.1 \(status) X\r\nContent-Type: \(type)\r\nContent-Length: \(response.count)\r\nConnection: close\r\n\r\n".utf8)
                reply.append(response)
                connection.send(content: reply, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        port = try await withCheckedThrowingContinuation { continuation in
            let pending = Mutex<CheckedContinuation<UInt16, Error>?>(continuation)
            listener.stateUpdateHandler = { state in
                let result: Result<UInt16, Error>
                switch state {
                case .ready: result = .success(listener.port?.rawValue ?? 0)
                case .failed(let error): result = .failure(error)
                case .cancelled: result = .failure(CancellationError())
                default: return
                }
                pending.withLock { taken in
                    taken?.resume(with: result)
                    taken = nil
                }
            }
            listener.start(queue: .global())
        }
        self.listener = listener
        self.bodies = bodies
    }

    func stop() { listener.cancel() }

    /// Reads headers and a Content-Length body. Nil when the connection closes first.
    private static func readRequest(_ connection: NWConnection, _ buffer: Data, done: @escaping @Sendable (Data?) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, isComplete, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            guard error == nil else { return done(nil) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let headers = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).lowercased()
                let length = headers.split(separator: "\r\n")
                    .first { $0.hasPrefix("content-length:") }
                    .flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
                let body = buffer[end.upperBound...]
                if body.count >= length { return done(Data(body.prefix(length))) }
            }
            if isComplete { return done(nil) }
            readRequest(connection, buffer, done: done)
        }
    }

    /// A streamed message whose one text block is `text` (the structured answer).
    static func message(text: String, model: String = "claude-opus-5-5", stop: String = "end_turn", cacheRead: Int = 2900) -> Data {
        let quoted = String(decoding: try! JSONEncoder().encode(text), as: UTF8.self)
        let events: [(String, String)] = [
            ("message_start", #"{"type":"message_start","message":{"id":"msg_1","type":"message","role":"assistant","content":[],"model":"\#(model)","usage":{"input_tokens":3000,"output_tokens":1,"cache_read_input_tokens":\#(cacheRead),"cache_creation_input_tokens":0}}}"#),
            ("content_block_start", #"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#),
            ("content_block_delta", #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":\#(quoted)}}"#),
            ("content_block_stop", #"{"type":"content_block_stop","index":0}"#),
            ("message_delta", #"{"type":"message_delta","delta":{"stop_reason":"\#(stop)","stop_sequence":null},"usage":{"output_tokens":40}}"#),
            ("message_stop", #"{"type":"message_stop"}"#),
        ]
        return Data(events.map { "event: \($0.0)\ndata: \($0.1)\n\n" }.joined().utf8)
    }

    /// An API error body.
    static func error(type: String, message: String) -> Data {
        Data(#"{"type":"error","error":{"type":"\#(type)","message":"\#(message)"}}"#.utf8)
    }
}
