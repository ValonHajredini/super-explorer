import Darwin
import Foundation

/// A blocking Unix-socket client for the driver's JSON lines, kept off the cooperative thread pool: every request runs on
/// one private serial queue and the caller awaits it.
final class SocketClient: @unchecked Sendable {
    // all state is touched only on `queue`
    private let queue = DispatchQueue(label: "e2e.socket-client")
    private var fd: Int32 = -1
    private var buffer = Data()
    /// How long one request may take. The slowest ones (a click that waits 3 s for its element, typing a long text) stay far below.
    static let answerTimeoutSeconds = 60

    enum ClientError: Error, CustomStringConvertible {
        case cannotConnect(String)
        case closed
        case driver(String)
        case noAnswer(Int)
        var description: String {
            switch self {
            case .noAnswer(let seconds):
                return "the app did not answer its test driver within \(seconds) s — its main thread is busy (is a context menu, an alert or another modal thing open?)"
            case .cannotConnect(let path): return "cannot connect to the app's test driver at \(path)"
            case .closed: return "the app closed the test-driver connection (did it crash? see its log)"
            case .driver(let message): return "driver error: \(message)"
            }
        }
    }

    func connect(path: String) throws {
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { throw ClientError.cannotConnect(path) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        withUnsafeMutableBytes(of: &address.sun_path) { buf in
            for (i, b) in bytes.enumerated() where i < buf.count { buf[i] = UInt8(bitPattern: b) }
        }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            Darwin.close(s)
            throw ClientError.cannotConnect(path)
        }
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        // an app whose main thread is stuck (a modal menu or alert the test opened, a hang) never answers: fail the test
        // with a reason instead of hanging the whole suite
        var patience = timeval(tv_sec: Self.answerTimeoutSeconds, tv_usec: 0)
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        queue.sync { fd = s }
    }

    func close() {
        queue.sync {
            if fd >= 0 { Darwin.close(fd) }
            fd = -1
        }
    }

    /// Send `{"cmd": …, …params}` and wait for the answer; returns the `result`.
    func request(_ cmd: String, _ params: [String: Any] = [:]) async throws -> JSONValue {
        // the request is flattened to bytes here, so only `Data` crosses to the socket queue
        var request = params
        request["cmd"] = cmd
        var line = try JSONSerialization.data(withJSONObject: request)
        line.append(0x0A)
        let bytes = line
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try self.roundTrip(bytes)) } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func roundTrip(_ line: Data) throws -> JSONValue {
        guard fd >= 0 else { throw ClientError.closed }
        try writeAll(line)
        let response = try readLine()
        guard let object = try JSONSerialization.jsonObject(with: response) as? [String: Any] else { throw ClientError.closed }
        if (object["ok"] as? Bool) != true { throw ClientError.driver((object["error"] as? String) ?? "unknown error") }
        return JSONValue(any: object["result"])
    }

    private func writeAll(_ data: Data) throws {
        var offset = 0
        try data.withUnsafeBytes { raw in
            while offset < data.count {
                let n = write(fd, raw.baseAddress! + offset, data.count - offset)
                if n <= 0 { throw ClientError.closed }
                offset += n
            }
        }
    }

    private func readLine() throws -> Data {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<newline)
                buffer.removeSubrange(buffer.startIndex...newline)
                return line
            }
            let n = read(fd, &chunk, chunk.count)
            if n < 0, errno == EINTR { continue }
            if n < 0, errno == EAGAIN || errno == EWOULDBLOCK {
                // the answer to this request may still come and would be read as the answer to the next one: give the
                // connection up
                Darwin.close(fd)
                fd = -1
                throw ClientError.noAnswer(Self.answerTimeoutSeconds)
            }
            if n <= 0 { throw ClientError.closed }
            buffer.append(chunk, count: n)
        }
    }
}
