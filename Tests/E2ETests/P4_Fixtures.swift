import E2EKit
import Foundation
import zlib

/// A TCP listener on the loopback interface that only counts who knocks. The HTML preview's security fixture points its remote
/// picture, frame, script, style sheet and `fetch` at it: a page that reached "the network" is heard here, so "nothing was
/// loaded" is measured, not assumed. It answers every request with a tiny valid response and never leaves this Mac.
final class LoopbackListener: @unchecked Sendable {
    let port: Int
    private let descriptor: Int32
    private let lock = NSLock()
    private var heard: [String] = []
    private var closed = false

    /// What was asked for, as request lines ("GET /pixel.png HTTP/1.1"); a connection that said nothing is "(connection)".
    var requests: [String] { lock.withLock { heard } }

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0  // any free port
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0, listen(fd, 16) == 0 else {
            let code = errno
            close(fd)
            throw POSIXError(.init(rawValue: code) ?? .EIO)
        }
        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        port = Int(UInt16(bigEndian: actual.sin_port))
        descriptor = fd
        Thread.detachNewThread { [self] in serve() }
    }

    private func serve() {
        while true {
            let client = accept(descriptor, nil, nil)
            if client < 0 {
                if lock.withLock({ closed }) || errno != EINTR { return }
                continue
            }
            var timeout = timeval(tv_sec: 1, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var buffer = [UInt8](repeating: 0, count: 2048)
            let count = recv(client, &buffer, buffer.count, 0)
            var line = ""
            if count > 0 {
                let bytes = buffer[0..<count]
                // a SOCKS 5 greeting starts with 0x05: a client that takes this port for its proxy
                if bytes.first == 0x05 { line = "(socks5)" } else { line = String(decoding: bytes, as: UTF8.self).split(separator: "\r\n").first.map(String.init) ?? "" }
            }
            lock.withLock { heard.append(line.isEmpty ? "(connection)" : line) }
            let answer = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 2\r\nConnection: close\r\nAccess-Control-Allow-Origin: *\r\n\r\nok"
            _ = answer.withCString { send(client, $0, strlen($0), 0) }
            close(client)
        }
    }

    func stop() {
        lock.withLock { closed = true }
        shutdown(descriptor, SHUT_RDWR)
        close(descriptor)
    }

    /// Prove the listener hears: one request from this process.
    func knock() async throws {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/knock")!)
        request.timeoutInterval = 5
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        _ = try await URLSession(configuration: configuration).data(for: request)
    }
}

/// A UDP port on the loopback interface that counts what arrives: where a page's WebRTC would ask its "STUN server".
final class DatagramListener: @unchecked Sendable {
    let port: Int
    private let descriptor: Int32
    private let lock = NSLock()
    private var count = 0
    private var closed = false

    var datagrams: Int { lock.withLock { count } }

    init() throws {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        var timeout = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        guard bound == 0 else {
            close(fd)
            throw POSIXError(.EADDRINUSE)
        }
        port = Int(UInt16(bigEndian: actual.sin_port))
        descriptor = fd
        Thread.detachNewThread { [self] in serve() }
    }

    private func serve() {
        var buffer = [UInt8](repeating: 0, count: 2048)
        while !lock.withLock({ closed }) {
            if recv(descriptor, &buffer, buffer.count, 0) > 0 { lock.withLock { count += 1 } }
        }
        close(descriptor)
    }

    func stop() { lock.withLock { closed = true } }
}

/// Writes ZIP archives byte by byte for the e2e fixtures: an ordinary archive, one with a thousand entries, and the hostile ones no
/// archiver will make (`../evil.txt`, an absolute path, a link that points out). Entries are stored or deflated; CRCs are real.
struct ZipWriter {
    struct Item {
        var name: String
        var data: [UInt8]
        var mode: UInt32
        var deflate: Bool
    }
    private(set) var items: [Item] = []

    mutating func file(_ name: String, _ text: String, deflate: Bool = false) {
        items.append(Item(name: name, data: Array(text.utf8), mode: 0o100644, deflate: deflate))
    }
    mutating func file(_ name: String, bytes: [UInt8], deflate: Bool = false) {
        items.append(Item(name: name, data: bytes, mode: 0o100644, deflate: deflate))
    }
    mutating func folder(_ name: String) {
        items.append(Item(name: name.hasSuffix("/") ? name : name + "/", data: [], mode: 0o040755, deflate: false))
    }
    mutating func link(_ name: String, to target: String) {
        items.append(Item(name: name, data: Array(target.utf8), mode: 0o120777, deflate: false))
    }

    private static func deflated(_ bytes: [UInt8]) -> [UInt8] {
        var stream = z_stream()
        deflateInit2_(&stream, 6, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        defer { deflateEnd(&stream) }
        var input = bytes
        var output = [UInt8](repeating: 0, count: Int(deflateBound(&stream, uLong(max(1, bytes.count)))) + 64)
        let made: Int = input.withUnsafeMutableBufferPointer { source in
            output.withUnsafeMutableBufferPointer { target in
                stream.next_in = source.baseAddress
                stream.avail_in = uInt(source.count)
                stream.next_out = target.baseAddress
                stream.avail_out = uInt(target.count)
                zlib.deflate(&stream, Z_FINISH)
                return target.count - Int(stream.avail_out)
            }
        }
        return Array(output[0..<made])
    }

    func data() -> Data {
        var out: [UInt8] = []
        func u16(_ v: Int) { out.append(UInt8(v & 0xFF)); out.append(UInt8((v >> 8) & 0xFF)) }
        func u32(_ v: UInt32) { u16(Int(v & 0xFFFF)); u16(Int(v >> 16)) }
        // 4 December 2026, 10:12 (DOS date and time)
        let date = (2026 - 1980) << 9 | 12 << 5 | 4, time = 10 << 11 | 12 << 5
        struct Placed { var item: Item; var offset: Int; var packed: Int; var crc: UInt32; var name: [UInt8] }
        var placed: [Placed] = []
        for item in items {
            let payload = item.deflate ? Self.deflated(item.data) : item.data
            let name = Array(item.name.utf8)
            let crc = UInt32(item.data.withUnsafeBufferPointer { crc32(crc32(0, nil, 0), $0.baseAddress, uInt($0.count)) })
            placed.append(Placed(item: item, offset: out.count, packed: payload.count, crc: crc, name: name))
            u32(0x0403_4b50); u16(20); u16(0x800); u16(item.deflate ? 8 : 0); u16(time); u16(date)
            u32(crc); u32(UInt32(payload.count)); u32(UInt32(item.data.count)); u16(name.count); u16(0)
            out.append(contentsOf: name)
            out.append(contentsOf: payload)
        }
        let start = out.count
        for p in placed {
            u32(0x0201_4b50); u16(0x031E); u16(20); u16(0x800); u16(p.item.deflate ? 8 : 0); u16(time); u16(date)
            u32(p.crc); u32(UInt32(p.packed)); u32(UInt32(p.item.data.count)); u16(p.name.count); u16(0); u16(0); u16(0); u16(0)
            u32(p.item.mode << 16 | (p.item.name.hasSuffix("/") ? 0x10 : 0)); u32(UInt32(p.offset))
            out.append(contentsOf: p.name)
        }
        let size = out.count - start
        u32(0x0605_4b50); u16(0); u16(0); u16(placed.count); u16(placed.count); u32(UInt32(size)); u32(UInt32(start)); u16(0)
        return Data(out)
    }
}

enum P4 {
    static func entry(_ fx: Fixture, _ name: String) -> String { "entry:\(fx.path(name))" }
    static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
    static func names(_ path: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted() }
    static func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    /// What the preview pane says (`features.preview`) and what its renderer adds (`rendererState`).
    static func preview(_ state: AppState) -> JSONValue { state.feature("preview") }
    static func renderer(_ state: AppState) -> JSONValue { state.feature("preview")["rendererState"] }

    /// Every file below `root`, as paths relative to it (links are named, never followed).
    static func tree(_ root: String) -> [String] {
        guard let walker = FileManager.default.enumerator(atPath: root) else { return [] }
        return (walker.allObjects as? [String] ?? []).sorted()
    }

    /// A compositor screenshot (the real glass); a flat one is accepted only where the display is locked or asleep.
    static func shoot(_ app: SuperExplorerApp, _ name: String) async throws -> URL {
        var url = try await app.screenshot(name)
        for _ in 0..<5 where await app.lastScreenshotMethod != .compositor {
            try await Task.sleep(for: .seconds(4))
            url = try await app.screenshot(name)
        }
        return url
    }
}
