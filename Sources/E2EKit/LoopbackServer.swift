import Foundation
import Network
import os

/// A tiny HTTP server on this machine's loopback (`http://127.0.0.1:<port>/…`), for tests of what the app downloads (X19: the release feed
/// and the disk image). Answers `GET` only, one answer per connection, from a table the test fills (and may change while it runs).
public final class LoopbackServer: Sendable {
    public struct Response: Sendable {
        public var status: Int
        public var headers: [String: String]
        public var body: Data
        public init(status: Int = 200, headers: [String: String] = [:], body: Data = Data()) {
            self.status = status
            self.headers = headers
            self.body = body
        }
        public static func json(_ text: String, status: Int = 200) -> Response {
            Response(status: status, headers: ["Content-Type": "application/json"], body: Data(text.utf8))
        }
        public static func file(_ url: URL) throws -> Response {
            Response(headers: ["Content-Type": "application/octet-stream"], body: try Data(contentsOf: url))
        }
    }

    /// One request the server saw.
    public struct Request: Sendable, Equatable {
        public var path: String
        public var headers: [String: String]
    }

    private struct State {
        var routes: [String: Response] = [:]
        var requests: [Request] = []
    }

    private let listener: NWListener
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "se.e2e.loopback")
    public let port: UInt16

    /// Listens on a free port of the loopback interface only.
    public static func start() async throws -> LoopbackServer {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters)
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = OSAllocatedUnfairLock(initialState: false)
            listener.stateUpdateHandler = { newState in
                let first = once.withLock { done -> Bool in
                    guard !done else { return false }
                    switch newState {
                    case .ready, .failed: done = true; return true
                    default: return false
                    }
                }
                guard first else { return }
                switch newState {
                case .ready: continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error): continuation.resume(throwing: error)
                default: break
                }
            }
            // the connection handler is set before the listener starts, by the initialiser below
            listener.newConnectionHandler = { _ in }
            listener.start(queue: DispatchQueue(label: "se.e2e.loopback.listen"))
        }
        let server = LoopbackServer(listener: listener, port: port)
        listener.newConnectionHandler = { [weak server] connection in server?.serve(connection) }
        return server
    }

    private init(listener: NWListener, port: UInt16) {
        self.listener = listener
        self.port = port
    }

    /// `http://127.0.0.1:<port>/<path>`
    public func url(_ path: String) -> String { "http://127.0.0.1:\(port)/\(path.hasPrefix("/") ? String(path.dropFirst()) : path)" }

    /// Answer `path` (no leading slash needed) with `response`; `nil` takes the route away (404).
    public func set(_ path: String, _ response: Response?) {
        let key = path.hasPrefix("/") ? path : "/" + path
        state.withLock { $0.routes[key] = response }
    }

    /// Every request seen so far, oldest first.
    public var requests: [Request] { state.withLock { $0.requests } }

    public func requestCount(for path: String) -> Int {
        let key = path.hasPrefix("/") ? path : "/" + path
        return requests.filter { $0.path == key }.count
    }

    public func stop() { listener.cancel() }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self, let data, let text = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }
            let lines = text.components(separatedBy: "\r\n")
            let parts = (lines.first ?? "").split(separator: " ")
            let path = parts.count >= 2 ? String(parts[1]).components(separatedBy: "?")[0] : "/"
            var parsed: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                parsed[String(line[..<colon]).lowercased()] = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            }
            let headers = parsed
            let response: Response = self.state.withLock { state in
                state.requests.append(Request(path: path, headers: headers))
                return state.routes[path] ?? Response(status: 404, body: Data("not found".utf8))
            }
            var head = "HTTP/1.1 \(response.status) \(HTTPURLResponse.localizedString(forStatusCode: response.status))\r\n"
            head += "Content-Length: \(response.body.count)\r\nConnection: close\r\n"
            for (name, value) in response.headers { head += "\(name): \(value)\r\n" }
            head += "\r\n"
            connection.send(content: Data(head.utf8) + response.body, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
