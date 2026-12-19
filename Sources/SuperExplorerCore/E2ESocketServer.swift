import Darwin
import Foundation
import Synchronization

/// The test driver's transport (shared with NB3b's login helper, which has its own small test seam on the same socket protocol): a Unix-domain socket speaking JSON lines (one request line → one response line).
/// Everything here is `nonisolated` — it runs on its own threads and only ever hands `Data` to / from the main actor.
public nonisolated final class E2ESocketServer: Sendable {
    public typealias Handler = @Sendable (Data) async -> Data

    private let path: String
    private let handler: Handler
    private let listenFD = Mutex<Int32>(-1)
    private let stopped = Mutex<Bool>(false)

    public init(path: String, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    /// Why `start()` refused (for the app's log).
    public enum StartError: Error, CustomStringConvertible {
        case notPrivate(String)
        case inTheWay(String)
        case system(String)
        public var description: String {
            switch self {
            case .notPrivate(let dir): return "the socket's folder \(dir) must belong to this user and be closed to everyone else (mode 0700)"
            case .inTheWay(let path): return "\(path) exists and is not a socket"
            case .system(let call): return "\(call) failed: \(String(cString: strerror(errno)))"
            }
        }
    }

    /// Bind, listen and start accepting on a background thread.
    ///
    /// Whoever can connect can click, type and read file names in this app, so the socket is private twice over: its
    /// folder must be ours alone (0700 — E2EKit makes one per run), the socket itself is 0600, and a connection from
    /// another user is dropped. Nothing that is not a socket is ever unlinked.
    public func start() throws {
        let directory = (path as NSString).deletingLastPathComponent
        var info = stat()
        guard lstat(directory, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == geteuid(), info.st_mode & 0o077 == 0
        else { throw StartError.notPrivate(directory) }
        if lstat(path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFSOCK else { throw StartError.inTheWay(path) }
            unlink(path)  // a stale socket of ours
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw StartError.system("socket") }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            throw StartError.system("the socket path is too long (\(bytes.count) bytes) —")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (i, b) in bytes.enumerated() { buffer[i] = UInt8(bitPattern: b) }
        }
        let previousMask = umask(0o177)  // the socket is born 0600: there is no moment it is open to others
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(previousMask)
        guard bound == 0 else { close(fd); throw StartError.system("bind") }
        guard chmod(path, 0o600) == 0, listen(fd, 8) == 0 else {
            close(fd)
            unlink(path)
            throw StartError.system("listen")
        }
        listenFD.withLock { $0 = fd }
        let thread = Thread { [self] in acceptLoop(fd) }
        thread.name = "e2e-accept"
        thread.start()
    }

    public func stop() {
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
            if client < 0 {
                if errno == EINTR || errno == ECONNABORTED { continue }
                return
            }
            // only this user's processes may drive the app
            var uid: uid_t = 0
            var gid: gid_t = 0
            guard getpeereid(client, &uid, &gid) == 0, uid == geteuid() else {
                close(client)
                continue
            }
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
