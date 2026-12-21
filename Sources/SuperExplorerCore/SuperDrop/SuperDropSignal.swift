import CryptoKit
import Foundation
import Synchronization

/// NB13 (rule book §20): the Bluetooth signal — a rotating token with no name in it — and who can tell whose it is. Pure.
public enum SuperDropSignal {
    /// §20.3.2: a token is valid for one epoch of 15 minutes.
    public static let epochSeconds = 900.0
    /// §20.2.1: the first four bytes of the advertised service UUID (`SDB1`).
    public static let magic: [UInt8] = [0x53, 0x44, 0x42, 0x31]
    public static let tokenBytes = 16
    /// The part of the token an advertisement carries behind the magic (one 128-bit UUID = 4 + 12 bytes).
    public static let advertisedTokenBytes = 12
    public static let advertisementBytes = 16

    public static func epoch(of unix: Double) -> UInt64 { UInt64(max(0, (unix / epochSeconds).rounded(.down))) }

    /// §20.3.3: first 16 bytes of HMAC-SHA256(S, "sd-ble-1" ‖ epoch as 8 bytes big-endian).
    public static func token(key: Data, epoch: UInt64) -> [UInt8] {
        var message = Array("sd-ble-1".utf8)
        for shift in stride(from: 56, through: 0, by: -8) { message.append(UInt8((epoch >> UInt64(shift)) & 0xFF)) }
        let code = HMAC<SHA256>.authenticationCode(for: Data(message), using: SymmetricKey(data: key))
        return Array(code.prefix(tokenBytes))
    }

    /// What is put on the air: the magic and the first 12 bytes of the token (the 16 bytes of a service UUID).
    public static func advertisement(key: Data, epoch: UInt64) -> [UInt8] { magic + token(key: key, epoch: epoch).prefix(advertisedTokenBytes) }

    /// The 24 hex digits of the token part of an advertisement (what a line tells, §20.4.1).
    public static func advertisedTokenHex(key: Data, epoch: UInt64) -> String { hex(token(key: key, epoch: epoch).prefix(advertisedTokenBytes)) }

    public static func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 { bytes.map { String(format: "%02x", $0) }.joined() }

    public static func bytes(hex text: String) -> [UInt8]? {
        guard text.utf8.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        var index = text.utf8.startIndex
        while index != text.utf8.endIndex {
            let next = text.utf8.index(index, offsetBy: 2)
            guard let byte = UInt8(String(text[index..<next]), radix: 16) else { return nil }
            out.append(byte)
            index = next
        }
        return out
    }

    /// Is this a Super Drop signal at all (16 bytes, the magic first)?
    public static func isSignal(_ heard: [UInt8]) -> Bool { heard.count == advertisementBytes && Array(heard.prefix(4)) == magic }

    /// §20.3.4 (a): the computer whose held key makes `heard` in epoch −1, 0 or +1 (the first ID in ascending text order). `nil` = a stranger.
    public static func resolve(held: [String: Data], unix: Double, heard: [UInt8]) -> String? {
        guard isSignal(heard) else { return nil }
        let now = epoch(of: unix)
        for id in held.keys.sorted() {
            guard let key = held[id] else { continue }
            for e in [now &- 1, now, now &+ 1] where equalInConstantTime(advertisement(key: key, epoch: e), heard) { return id }
        }
        return nil
    }

    /// §20.3.4 (b): the computer that told this exact advertisement (24 hex digits after the magic) for an epoch that is not over.
    public static func resolve(told: [String: [String]], heard: [UInt8]) -> String? {
        guard isSignal(heard) else { return nil }
        let tokenHex = hex(heard.dropFirst(4))
        let wanted = Array(tokenHex.utf8)
        for id in told.keys.sorted() where (told[id] ?? []).contains(where: { equalInConstantTime(Array($0.utf8), wanted) }) { return id }
        return nil
    }

    /// §20.3.4: a token is compared without stopping at the first byte that differs (the length is not secret).
    static func equalInConstantTime(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for (x, y) in zip(a, b) { difference |= x ^ y }
        return difference == 0
    }

    /// A random signal key S.
    public static func makeKey() -> Data { Data(SymmetricKey(size: .bits256).withUnsafeBytes { Array($0) }) }
}

/// The signal key S of this computer and the keys of the computers that handed theirs over (§20.3.1, §20.3.5, §20.3.6), in one file only the app writes
/// (`<user data>/superdrop/signal.json`, 0600 in a 0700 folder). The login helper never opens it.
public struct SuperDropSignalKeys: Codable, Equatable, Sendable {
    public var own: String?
    public var held: [String: String]
    public init(own: String? = nil, held: [String: String] = [:]) {
        self.own = own
        self.held = held
    }

    public static let maxHeld = 2000

    public var ownKey: Data? { own.flatMap { SuperDropSignal.bytes(hex: $0) }.map { Data($0) } }
    public var heldKeys: [String: Data] {
        var out: [String: Data] = [:]
        for (id, text) in held { if let bytes = SuperDropSignal.bytes(hex: text), bytes.count == 32 { out[id] = Data(bytes) } }
        return out
    }

    public static func parse(_ text: String) -> Data? {
        guard text.utf8.count == 64, text == text.lowercased(), let bytes = SuperDropSignal.bytes(hex: text) else { return nil }
        return Data(bytes)
    }
}

/// Reading and writing that file. Thread-safe; a damaged file reads as no keys (a new own key is made when one is needed).
public final class SuperDropSignalStore: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var cache: SuperDropSignalKeys?
    public init(url: URL) { self.url = url }

    private func read() -> SuperDropSignalKeys {
        if let cache { return cache }
        let value = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SuperDropSignalKeys.self, from: $0) } ?? SuperDropSignalKeys()
        cache = value
        return value
    }

    private func write(_ value: SuperDropSignalKeys) {
        cache = value
        let folder = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        _ = chmod(folder.path, 0o700)   // a folder that already existed keeps the mode it had: S's folder is the owner's alone
        guard let data = try? JSONEncoder().encode(value) else { return }
        let temporary = folder.appendingPathComponent(".signal-\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        if rename(temporary.path, url.path) != 0 { try? FileManager.default.removeItem(at: temporary) }
    }

    /// This computer's S; made (and kept) the first time it is asked for.
    public func own() -> Data {
        lock.withLock {
            var value = read()
            if let key = value.ownKey, key.count == 32 { return key }
            let key = SuperDropSignal.makeKey()
            value.own = SuperDropSignal.hex(key)
            write(value)
            return key
        }
    }

    /// §20.3.6: a new S for this computer (the old one stops resolving it).
    @discardableResult public func rotateOwn() -> Data {
        lock.withLock {
            var value = read()
            let key = SuperDropSignal.makeKey()
            value.own = SuperDropSignal.hex(key)
            write(value)
            return key
        }
    }

    public func held() -> [String: Data] { lock.withLock { read().heldKeys } }
    public func ownIfAny() -> Data? { lock.withLock { read().ownKey } }

    /// §20.3.5: store (or replace) the S a trusted computer handed over.
    public func setHeld(id: String, key: Data) {
        lock.withLock {
            var value = read()
            guard key.count == 32, value.held[id] != nil || value.held.count < SuperDropSignalKeys.maxHeld else { return }
            value.held[id] = SuperDropSignal.hex(key)
            write(value)
        }
    }

    /// §20.3.6: forget the S of a computer that is no longer trusted.
    public func forget(id: String) {
        lock.withLock {
            var value = read()
            guard value.held.removeValue(forKey: id) != nil else { return }
            write(value)
        }
    }

    /// Keep only the keys of these computers (the trusted ones).
    public func keepOnly(_ ids: Set<String>) {
        lock.withLock {
            var value = read()
            let before = value.held.count
            value.held = value.held.filter { ids.contains($0.key) }
            if value.held.count != before { write(value) }
        }
    }
}
