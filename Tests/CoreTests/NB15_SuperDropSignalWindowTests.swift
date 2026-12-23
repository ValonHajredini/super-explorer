import Foundation
import Testing

@testable import SuperExplorerCore

/// NB15 (rule book §20.3.1) — what the login helper may know of the Bluetooth keys: derived tokens for three days, never S, never a held key.
@Suite("NB15 · The signal window")
struct SuperDropSignalWindowTests {
    private func folder() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp/se-nb15-window-\(UUID().uuidString.lowercased().prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func id(_ n: UInt8) -> String { SuperDropID(bytes: [UInt8](repeating: n, count: 20))!.string }
    private let now = 1_800_000_000.0

    @Test("The window holds the tokens the keys make, and the helper advertises and resolves with them")
    func tokens() throws {
        let own = SuperDropSignal.makeKey(), a = SuperDropSignal.makeKey()
        let window = SuperDropSignalWindow.make(ownKey: own, held: [id(1): a], trusted: [id(1)], now: now)
        let epoch = SuperDropSignal.epoch(of: now)
        #expect(window.advertisement(unix: now) == SuperDropSignal.advertisement(key: own, epoch: epoch))
        // a trusted computer's advertisement of this epoch, the one before and the one after resolve; two epochs away does not
        for offset in -1...1 {
            let heard = SuperDropSignal.advertisement(key: a, epoch: UInt64(Int64(epoch) + Int64(offset)))
            #expect(window.resolve(unix: now, heard: heard) == id(1))
        }
        #expect(window.resolve(unix: now, heard: SuperDropSignal.advertisement(key: a, epoch: epoch + 2)) == nil)
        // a stranger, and this computer's own advertisement, resolve to nobody
        #expect(window.resolve(unix: now, heard: SuperDropSignal.advertisement(key: SuperDropSignal.makeKey(), epoch: epoch)) == nil)
        #expect(window.resolve(unix: now, heard: SuperDropSignal.advertisement(key: own, epoch: epoch)) == nil)
        #expect(window.resolve(unix: now, heard: [1, 2, 3]) == nil)
    }

    @Test("Only trusted computers get a row, at most 63 of them; a held key of a computer nobody trusts is not used")
    func rows() {
        let own = SuperDropSignal.makeKey()
        var held: [String: Data] = [:]
        for n in 1...90 { held[id(UInt8(n))] = SuperDropSignal.makeKey() }
        let window = SuperDropSignalWindow.make(ownKey: own, held: held, trusted: Set(held.keys), now: now)
        #expect(window.computers.count == SuperDropSignalWindow.maxComputers - 1)
        let few = SuperDropSignalWindow.make(ownKey: own, held: held, trusted: [id(2), id(3)], now: now)
        #expect(Set(few.computers.keys) == [id(2), id(3)])
        let nobody = SuperDropSignalWindow.make(ownKey: own, held: held, trusted: [], now: now)
        #expect(nobody.computers.isEmpty)
        // a trusted computer whose key was never handed over has no row
        #expect(SuperDropSignalWindow.make(ownKey: own, held: [:], trusted: [id(2)], now: now).computers.isEmpty)
    }

    @Test("Three days: the window runs out, and then the helper advertises and resolves nothing")
    func horizon() throws {
        let own = SuperDropSignal.makeKey(), a = SuperDropSignal.makeKey()
        let window = SuperDropSignalWindow.make(ownKey: own, held: [id(1): a], trusted: [id(1)], now: now)
        let threeDays = 3 * 86_400.0
        #expect(window.state(at: now + threeDays - 3600) == nil)
        #expect(window.advertisement(unix: now + threeDays - 3600) != nil)
        #expect(window.state(at: now + threeDays + 3600) == .usedUp)
        #expect(window.advertisement(unix: now + threeDays + 3600) == nil)
        let late = now + threeDays + 3600
        #expect(window.resolve(unix: late, heard: SuperDropSignal.advertisement(key: a, epoch: SuperDropSignal.epoch(of: late))) == nil)
        // a clock set far back is "not yet", not a token
        #expect(window.state(at: now - 86_400) == .notYet)
        #expect(window.advertisement(unix: now - 86_400) == nil)
    }

    @Test("The file holds only 12-byte tokens: no S, no held key, in no encoding")
    func noSecretsInTheFile() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let own = SuperDropSignal.makeKey(), a = SuperDropSignal.makeKey()
        let url = SuperDropSignalWindow.url(userData: dir)
        try SuperDropSignalWindow.make(ownKey: own, held: [id(1): a], trusted: [id(1)], now: now).write(to: url)
        let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        for key in [own, a] {
            #expect(!text.contains(SuperDropSignal.hex(key)))
            #expect(!text.contains(key.base64EncodedString()))
            // not even the first 12 bytes of the key, which is what a careless "token" would be
            #expect(!text.contains(SuperDropSignal.hex(key.prefix(12))))
        }
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
        #expect(Set(object.keys) == ["version", "written", "from", "own", "computers"])
        let row = object["own"] as! String
        #expect(row.count == SuperDropSignalWindow.epochCount * SuperDropSignal.advertisedTokenBytes * 2)
        #expect(text.utf8.count < 100 * 1024)  // an app with a few trusted computers: tens of KB, not megabytes
    }

    @Test("Atomic, 0600 in a 0700 folder; a file round-trips")
    func fileMode() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = SuperDropSignalWindow.url(userData: dir)
        let made = SuperDropSignalWindow.make(ownKey: SuperDropSignal.makeKey(), held: [id(1): SuperDropSignal.makeKey()], trusted: [id(1)], now: now)
        try made.write(to: url)
        let file = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as! Int
        let folder = try FileManager.default.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.posixPermissions] as! Int
        #expect(file == 0o600 && folder == 0o700)
        #expect(SuperDropSignalWindow.read(from: url) == .window(made))
        SuperDropSignalWindow.remove(at: url)
        #expect(SuperDropSignalWindow.read(from: url) == .unusable(.missing))
    }

    @Test("Damage, another version, a link, a file of the wrong name or a short row is no Bluetooth: no token is ever invented")
    func unusable() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = SuperDropSignalWindow.url(userData: dir)
        let made = SuperDropSignalWindow.make(ownKey: SuperDropSignal.makeKey(), held: [id(1): SuperDropSignal.makeKey()], trusted: [id(1)], now: now)
        try made.write(to: url)
        let good = try Data(contentsOf: url)
        // damage
        try Data("{not json".utf8).write(to: url)
        #expect(SuperDropSignalWindow.read(from: url) == .unusable(.damaged))
        try Data().write(to: url)
        #expect(SuperDropSignalWindow.read(from: url) == .unusable(.damaged))
        // another version
        var object = try JSONSerialization.jsonObject(with: good) as! [String: Any]
        object["version"] = 2
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        #expect(SuperDropSignalWindow.read(from: url) == .unusable(.wrongVersion))
        // an own row of the wrong length is not a window
        object["version"] = 1
        object["own"] = "00ff"
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        #expect(SuperDropSignalWindow.read(from: url) == .unusable(.noOwnRow))
        // a damaged ROW of a trusted computer costs only that computer
        object = try JSONSerialization.jsonObject(with: good) as! [String: Any]
        var computers = object["computers"] as! [String: String]
        computers[id(1)] = "zz"
        computers[id(2)] = made.computers[id(1)].map { SuperDropSignal.hex($0.flatMap { $0 }) }
        object["computers"] = computers
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        #expect(SuperDropSignalWindow.read(from: url).window?.computers.keys.sorted() == [id(2)])
        // a link is nothing
        try good.write(to: url)
        let link = dir.appendingPathComponent("elsewhere/signal-window.json")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        #expect(SuperDropSignalWindow.read(from: link) == .unusable(.damaged))
        // an oversized file is nothing
        try Data(repeating: 0x20, count: SuperDropSignalWindow.maxBytes + 10).write(to: url)
        #expect(SuperDropSignalWindow.read(from: url) == .unusable(.damaged))
    }

    @Test("The reader refuses signal.json by name, and no source of the helper mentions the key file or its store")
    func helperNeverOpensSignalJSON() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let keys = dir.appendingPathComponent("signal.json")
        try SuperDropSignalKeys(own: SuperDropSignal.hex(SuperDropSignal.makeKey()), held: [:]).encodedForTest().write(to: keys)
        #expect(SuperDropSignalWindow.read(from: keys) == .unusable(.wrongFile))
        // the helper's sources: no `signal.json`, no `SuperDropSignalStore`, no `SuperDropSignalKeys`
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/SuperDropHelper")
        let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for word in ["signal.json", "SuperDropSignalStore", "SuperDropSignalKeys", "heldKeys", "ownKey"] {
                #expect(!text.contains(word), "\(file.lastPathComponent) mentions \(word)")
            }
        }
    }
}

private extension SuperDropSignalKeys {
    func encodedForTest() throws -> Data { try JSONEncoder().encode(self) }
}
