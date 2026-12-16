import AVFoundation
import E2EKit
import Foundation
import Network
import Synchronization
import Testing

/// A loopback port that counts who connects.
private final class Listener: Sendable {
    private let listener: NWListener
    private let count = Mutex(0)
    var connections: Int { count.withLock { $0 } }

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    /// The port, once it is listening.
    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [self] connection in
            count.withLock { $0 += 1 }
            connection.cancel()
        }
        listener.start(queue: .global())
        for _ in 0..<200 {
            if let port = listener.port?.rawValue, port != 0 { return port }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CocoaError(.featureUnsupported)
    }

    func stop() { listener.cancel() }
}

/// H1 — Get Info reads a movie through the restricted asset: what it says about the file is what it said before.
@Suite("H1 · Get Info on a movie", .serialized)
struct H1_GetInfoMediaTests {
    @Test("⌘I on a movie shows its size, length and codec")
    func movieFacts() async throws {
        let env = try I1_GetInfoTests.makeEnv()
        defer { env.cleanup() }
        try await P6MediaFixtures.video(at: URL(fileURLWithPath: env.path("clip.mp4")), width: 320, height: 180, seconds: 2)
        try await I1_GetInfoTests.launch(env) { app in
            let file = env.path("clip.mp4")
            try await I1_GetInfoTests.select(app, env, ["clip.mp4"])
            #expect(try await app.key("cmd+i") == "menu")
            try await I1_GetInfoTests.waitWindow(app, file)
            try await app.waitUntil("the metadata is read") {
                $0.feature("get-info")["windows"].array.first { $0["targets"].strings == [file] }?["metadataLoaded"].bool == true
            }
            let rows = I1_GetInfoTests.rows(try await I1_GetInfoTests.window(app, file))
            #expect(I1_GetInfoTests.digits(rows["dimensions"]) == "320180", "\(rows)")
            #expect(rows["duration"]?.contains("2") == true, "\(rows)")
            #expect(rows["codecs"] == "H.264", "\(rows)")
        }
    }

    @Test("selecting and ⌘I on movies that point at the network make no connection")
    func staysOffline() async throws {
        let env = try I1_GetInfoTests.makeEnv()
        defer { env.cleanup() }
        let listener = try Listener()
        defer { listener.stop() }
        let port = try await listener.start()
        let names = ["reference.mov", "alternate.mov", "playlist.mov", "playlist.mp4"]
        try await Self.referenceMovie(at: env.path("reference.mov"), to: "http://127.0.0.1:\(port)/media.mov", in: env)
        try Self.alternateMovie(to: "http://127.0.0.1:\(port)/other.mov").write(to: URL(fileURLWithPath: env.path("alternate.mov")))
        for name in ["playlist.mov", "playlist.mp4"] {
            let text = "#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:2.0,\nhttp://127.0.0.1:\(port)/\(name).ts\n#EXT-X-ENDLIST\n"
            try Data(text.utf8).write(to: URL(fileURLWithPath: env.path(name)))
        }
        try await I1_GetInfoTests.launch(env) { app in
            for name in names {
                let file = env.path(name)
                try await I1_GetInfoTests.select(app, env, [name])  // the preview pane reads it too
                #expect(try await app.key("cmd+i") == "menu")
                try await I1_GetInfoTests.waitWindow(app, file)
                try await app.waitUntil(timeout: 30, "the metadata of \(name) is read") {
                    $0.feature("get-info")["windows"].array.first { $0["targets"].strings == [file] }?["metadataLoaded"].bool == true
                }
                try await app.key("cmd+w")
                try await I1_GetInfoTests.waitCount(app, 0)
            }
            try await Task.sleep(for: .seconds(2))
            #expect(listener.connections == 0)
        }
        // the listener does hear a connection, so the zero above means something
        _ = try? await URLSession.shared.data(from: #require(URL(string: "http://127.0.0.1:\(port)/self-test")))
        #expect(listener.connections > 0)
    }

    // MARK: crafted movies

    private static func be32(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) } }
    private static func atom(_ type: String, _ body: Data) -> Data { be32(body.count + 8) + Data(type.utf8) + body }

    /// A classic reference movie: `moov/rmra` names another movie by address.
    private static func alternateMovie(to address: String) -> Data {
        let target = Data(address.utf8) + Data([0])
        let reference = atom("rdrf", be32(0) + Data("url ".utf8) + be32(target.count) + target)
        let brand = atom("ftyp", Data("qt  ".utf8) + be32(0) + Data("qt  ".utf8))
        return brand + atom("moov", atom("rmra", atom("rmda", reference)))
    }

    /// A real reference movie (a header only, its pictures in another file) whose data reference is then pointed at `address`.
    private static func referenceMovie(at path: String, to address: String, in env: I1_GetInfoTests.Env) async throws {
        let real = URL(fileURLWithPath: env.path("source.mov")), header = URL(fileURLWithPath: path)
        try await P6MediaFixtures.video(at: real, width: 64, height: 64, seconds: 1, container: .mov)
        let source = AVURLAsset(url: real)
        let track = try #require(try await source.loadTracks(withMediaType: .video).first)
        let movie = AVMutableMovie()
        movie.defaultMediaDataStorage = AVMediaDataStorage(url: URL(fileURLWithPath: env.path("unused.bin")))
        let out = try #require(movie.addMutableTrack(withMediaType: .video, copySettingsFrom: track))
        out.mediaDataStorage = nil
        try out.insertTimeRange(
            CMTimeRange(start: .zero, duration: try await source.load(.duration)), of: track, at: .zero, copySampleData: false)
        try movie.writeHeader(to: header, fileType: .mov, options: .truncateDestinationToMovieHeaderOnly)

        var bytes = try Data(contentsOf: header)
        var found: [(range: Range<Int>, type: String)] = []
        func walk(_ range: Range<Int>) {
            var at = range.lowerBound
            while at + 8 <= range.upperBound {
                let size = bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
                guard size >= 8, at + size <= range.upperBound else { return }
                let type = String(decoding: bytes[at + 4..<at + 8], as: UTF8.self)
                found.append((at..<at + size, type))
                if ["moov", "trak", "mdia", "minf", "dinf"].contains(type) { walk(at + 8..<at + size) }
                at += size
            }
        }
        walk(0..<bytes.count)
        // the media's own data reference (under minf), not a handler's
        let data = try #require(found.first { $0.type == "minf" }).range
        let old = try #require(found.first { $0.type == "dref" && data.contains($0.range.lowerBound) }).range
        let new = atom("dref", be32(0) + be32(1) + atom("url ", be32(0) + Data(address.utf8) + Data([0])))
        for parent in found where parent.range.lowerBound < old.lowerBound && parent.range.upperBound >= old.upperBound {
            bytes.replaceSubrange(parent.range.lowerBound..<parent.range.lowerBound + 4, with: be32(parent.range.count + new.count - old.count))
        }
        bytes.replaceSubrange(old, with: new)
        try bytes.write(to: header)
        #expect(bytes.range(of: Data(address.utf8)) != nil)
    }
}
