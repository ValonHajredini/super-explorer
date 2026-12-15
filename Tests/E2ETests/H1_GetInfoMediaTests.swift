import E2EKit
import Foundation
import Testing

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
}
