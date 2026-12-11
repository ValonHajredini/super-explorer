import Darwin
import Foundation
import Synchronization

/// The test driver's transport: a Unix-domain socket speaking JSON lines (one request line → one response line).
/// Everything here is `nonisolated` — it runs on its own threads and only ever hands `Data` to / from the main actor.
nonisolated final class E2ESocketServer: Sendable {
    typealias Handler = @Sendable (Data) async -> Data

    private let path: String
    private let handler: Handler
    private let listenFD = Mutex<Int32>(-1)
    private let stopped = Mutex<Bool>(false)

    init(path: String, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    /// Bind, listen and start accepting on a background thread. Returns false when the socket cannot be created.
    func start() -> Bool {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { close(fd); return false }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (i, b) in bytes.enumerated() { buffer[i] = UInt8(bitPattern: b) }
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(fd, 8) == 0 else { close(fd); return false }
        listenFD.withLock { $0 = fd }
        let thread = Thread { [self] in acceptLoop(fd) }
        thread.name = "e2e-accept"
        thread.start()
        return true
    }

    func stop() {
        stopped.withLock { $0 = true }
        let fd = listenFD.withLock { value -> Int32 in
            let v = value
            value = -1
            return v
        }
        if fd >= 0 { close(fd) }
        unlink(path)
    }

    private func acceptLoop(_ fd: Int32) {
        while !stopped.withLock({ $0 }) {
            let client = accept(fd, nil, nil)
            if client < 0 { return }
            var one: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            let thread = Thread { [self] in serve(client) }
            thread.name = "e2e-client"
            thread.start()
        }
    }

    /// Reads request lines until the peer closes; answers each in order.
    private func serve(_ client: Int32) {
        defer { close(client) }
        var pending = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = read(client, &chunk, chunk.count)
            if n <= 0 { return }
            pending.append(chunk, count: n)
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = pending.subdata(in: pending.startIndex..<newline)
                pending.removeSubrange(pending.startIndex...newline)
                if line.isEmpty { continue }
                var response = answer(line)
                response.append(0x0A)
                if !writeAll(client, response) { return }
            }
        }
    }

    /// Run the (main-actor, async) handler to completion from this plain thread.
    private func answer(_ line: Data) -> Data {
        let box = ResultBox()
        let handler = self.handler
        Task {
            let data = await handler(line)
            box.finish(data)
        }
        return box.wait()
    }

    private func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        var offset = 0
        return data.withUnsafeBytes { raw -> Bool in
            while offset < data.count {
                let n = write(fd, raw.baseAddress! + offset, data.count - offset)
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
    }
}

private nonisolated final class ResultBox: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let value = Mutex<Data>(Data())

    func finish(_ data: Data) {
        value.withLock { $0 = data }
        semaphore.signal()
    }

    func wait() -> Data {
        semaphore.wait()
        return value.withLock { $0 }
    }
}
