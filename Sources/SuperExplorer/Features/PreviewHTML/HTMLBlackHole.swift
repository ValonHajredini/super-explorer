import Foundation
import Network

/// Where every network connection of the HTML preview's web view is sent: nowhere. The web view's data store is given ONE proxy —
/// a SOCKS proxy "at" a loopback port that this app holds and never listens on — with no failover, so whatever asks for a
/// connection (a picture, a frame, a `preconnect` hint, the connection WebKit opens ahead of a link click before anybody is asked,
/// a DNS lookup: a SOCKS proxy resolves names itself) is refused by this Mac's own kernel and never leaves it.
///
/// The port is ours for the life of the app: a socket bound to `127.0.0.1:<any free port>` that never calls `listen` refuses every
/// connection, and nobody else can take the port while it is bound. If the bind fails, the "discard" port 9 stands in.
@MainActor
enum HTMLBlackHole {
    private static var descriptor: Int32 = -1
    private(set) static var port: UInt16 = 0

    /// The port nothing answers on (bound on first use).
    static func reservedPort() -> UInt16 {
        if port != 0 { return port }
        // e2e only: a test listens on the "proxy" port itself, to hear that every connection is sent there and none goes around it
        if AppServices.shared.environment.isE2E, let given = ProcessInfo.processInfo.environment["SE_HTML_PROXY_PORT"].flatMap(UInt16.init), given != 0 {
            port = given
            return port
        }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        var bound = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        if fd >= 0,
            withUnsafePointer(to: &address, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }) == 0,
            withUnsafeMutablePointer(to: &bound, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }) == 0,
            bound.sin_port != 0
        {
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            descriptor = fd  // kept open, never listened on
            port = UInt16(bigEndian: bound.sin_port)
        } else {
            if fd >= 0 { close(fd) }
            port = 9
        }
        return port
    }

    /// The proxy configuration for a web view's data store: everything goes to the port nothing answers on, and nothing goes around it.
    static func proxyConfigurations() -> [ProxyConfiguration] {
        guard let port = NWEndpoint.Port(rawValue: reservedPort()) else { return [] }
        var proxy = ProxyConfiguration(socksv5Proxy: .hostPort(host: .ipv4(.loopback), port: port))
        proxy.allowFailover = false
        return [proxy]
    }
}
