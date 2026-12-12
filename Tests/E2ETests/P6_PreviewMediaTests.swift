import AppKit
import E2EKit
import Foundation
import Testing

/// P6 — Preview video and audio. Every test launches the real `dist/Super Explorer.app` on a fixture folder of media made by
/// AVFoundation (see `P6MediaFixtures`) and drives it through the in-process test driver. The player is muted under e2e
/// (`SE_E2E=1`): playback is real — time moves, `playing` is true — but nothing is ever heard.
@Suite("P6 · Preview video and audio")
struct P6_PreviewMediaTests {
    // MARK: reading the pane

    struct Preview {
        let json: JSONValue
        var title: String { json["title"].string ?? "" }
        var subtitle: String { json["subtitle"].string ?? "" }
        var width: Double { json["width"].double ?? 0 }
        var renderer: String? { json["renderer"].string }
        var rows: [String: String] {
            Dictionary(uniqueKeysWithValues: json["rows"].array.map { ($0["label"].string ?? "", $0["value"].string ?? "") })
        }
        var rowLabels: [String] { json["rows"].array.map { $0["label"].string ?? "" } }
        var media: JSONValue { json["rendererState"] }
        var phase: String { media["phase"].string ?? "" }
        var playing: Bool { media["playing"].bool ?? false }
        var time: Double { media["currentTime"].double ?? 0 }
    }

    static func preview(_ state: AppState) -> Preview { Preview(json: state.feature("preview")) }
    static func entry(_ fx: Fixture, _ name: String) -> String { "entry:\(fx.path(name))" }
    static func playingCount(_ state: AppState) -> Int { state.feature("preview-media")["playing"].int ?? -1 }

    /// Select `name` and wait until the pane has read it (a player, a card, or a message).
    static func select(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String, until phase: String = "ready") async throws {
        try await app.click(identifier: entry(fx, name))
        try await app.waitUntil("\(name) is previewed (\(phase))") {
            let p = Self.preview($0)
            return p.title == name && p.renderer == "preview.media" && p.phase == phase
        }
    }

    /// A folder with a 2-second video and a few sounds.
    static func makeFolder(extra: [String: Fixture.Node] = [:]) async throws -> Fixture {
        var tree: [String: Fixture.Node] = ["notes.txt": "plain notes"]
        for (name, node) in extra { tree[name] = node }
        let fx = try Fixture.make(tree)
        try await P6MediaFixtures.video(at: URL(fileURLWithPath: fx.path("clip.mp4")))
        try P6MediaFixtures.tone(at: URL(fileURLWithPath: fx.path("tone.aiff")))
        try P6MediaFixtures.tone(at: URL(fileURLWithPath: fx.path("tone.wav")))
        return fx
    }

    // MARK: video

    @Test("a video shows its poster, plays only on request and says its size and length")
    func video() async throws {
        let fx = try await Self.makeFolder()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: Self.entry(fx, "notes.txt"))
            try await app.waitUntil("notes are previewed") { Self.preview($0).title == "notes.txt" }
            let paneWidth = Self.preview(try await app.state()).width
            #expect(paneWidth > 0)

            // ---- the poster frame, the rows, the pane's width ----
            try await Self.select(app, fx, "clip.mp4")
            try await app.waitUntil("the poster frame is on the player") { Self.preview($0).media["posterVisible"].bool == true }
            var p = Self.preview(try await app.state())
            #expect(p.renderer == "preview.media" && p.subtitle.hasPrefix("MPEG-4 movie · "))
            #expect(p.media["presentation"].string == "video" && p.media["controls"].string == "inline")
            #expect(p.media["dimensions"].string == "640 × 360" && p.media["durationText"].string == "0:02")
            #expect(abs((p.media["duration"].double ?? 0) - 2) < 0.1)
            #expect(p.media["posterPixels"]["width"].double == 640, "the poster is the video's own picture at full size: \(p.media["posterPixels"])")
            #expect(p.rows["Duration"] == "0:02" && p.rows["Dimensions"] == "640 × 360" && p.rows["Frame Rate"] == "15 fps" && p.rows["Codecs"] == "H.264")
            #expect(p.rowLabels == ["Created", "Modified", "Duration", "Dimensions", "Frame Rate", "Codecs", "Where"], "\(p.rowLabels)")
            #expect(p.width == paneWidth, "a video never resizes the pane: \(paneWidth) → \(p.width)")
            let box = p.media["stage"]["width"].double ?? 0
            let shown = p.media["player"]
            let w = shown["width"].double ?? 0, h = shown["height"].double ?? 0
            #expect(box > 0 && w == box, "fitted to the pane's width: \(w) in \(box)")
            #expect(abs(w / h - 640.0 / 360.0) < 0.02, "in the video's own shape")

            // ---- nothing plays by itself, with or without sound ----
            try await Task.sleep(for: .milliseconds(800))
            var st = try await app.state()
            p = Self.preview(st)
            #expect(!p.playing && p.time == 0 && Self.playingCount(st) == 0, "nothing autoplays")
            #expect(p.media["muted"].bool == true && p.media["volume"].double == 0, "under e2e nothing is ever heard")

            // ---- play and pause from the menu (⌘↩) ----
            let play = try await app.menu(["View", "Play"], perform: false)
            #expect(play.found && play.enabled, "View ▸ Play is live while a video is previewed: \(play)")
            try await app.menu(["View", "Play"])
            try await app.waitUntil("it plays") { Self.preview($0).playing && Self.preview($0).time > 0.15 }
            st = try await app.state()
            p = Self.preview(st)
            #expect(p.media["posterVisible"].bool == false, "the player's own picture takes over from the poster")
            #expect(Self.playingCount(st) == 1)
            let pause = try await app.menu(["View", "Pause"], perform: false)
            #expect(pause.found && pause.enabled, "the menu line reads Pause while it plays")
            try await app.menu(["View", "Pause"])
            try await app.waitUntil("it pauses") { !Self.preview($0).playing }
            let paused = Self.preview(try await app.state()).time
            try await Task.sleep(for: .milliseconds(400))
            #expect(Self.preview(try await app.state()).time == paused, "paused means paused")

            // ---- the player's own play button, with a real click ----
            try await app.click(label: "play", role: "AXCheckBox")
            try await app.waitUntil("the play button plays") { Self.preview($0).playing }
            try await app.waitUntil("the clip ends by itself") { Self.preview($0).media["ended"].bool == true && !Self.preview($0).playing }
            #expect(Self.preview(try await app.state()).time >= 1.8, "it played to the end")
            // play again from the end: from the start
            try await app.menu(["View", "Play"])
            try await app.waitUntil("it plays again") { Self.preview($0).playing && Self.preview($0).time < 1.5 }
        }
    }

    // MARK: audio

    @Test("AIFF, WAV and M4A play in the pane; tags and the cover show on the card, the length in the rows")
    func audio() async throws {
        let fx = try await Self.makeFolder()
        defer { fx.delete() }
        try await P6MediaFixtures.taggedM4A(
            at: URL(fileURLWithPath: fx.path("song.m4a")), title: "Test Tone", artist: "Sine Wave", album: "Fixtures", cover: P6MediaFixtures.cover())
        try await P6MediaFixtures.taggedM4A(
            at: URL(fileURLWithPath: fx.path("plain.m4a")), title: "", artist: "", album: "", cover: nil, seconds: 1)
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // ---- an AIFF (Hap's Q2.9: AIFF sounds play) ----
            try await Self.select(app, fx, "tone.aiff")
            var p = Self.preview(try await app.state())
            #expect(p.subtitle.hasPrefix("AIFF audio · "), "\(p.subtitle)")
            #expect(p.media["presentation"].string == "audio" && p.media["controls"].string == "inline")
            #expect(p.media["hasArtwork"].bool == false && p.media["title"].isNull && p.media["artist"].isNull, "no tags, no lines: the card has the note only")
            #expect(p.rowLabels == ["Created", "Modified", "Duration", "Codecs", "Where"], "no picture, so no Dimensions or Frame Rate: \(p.rowLabels)")
            #expect(p.rows["Duration"] == "0:02" && p.rows["Codecs"] == "PCM")
            #expect(p.media["player"]["hidden"].bool == false)
            var st = try await app.state()
            #expect(Self.playingCount(st) == 0, "nothing autoplays")
            try await app.menu(["View", "Play"])
            try await app.waitUntil("the AIFF plays") { Self.preview($0).playing && Self.preview($0).time > 0.2 }
            st = try await app.state()
            #expect(Self.preview(st).media["muted"].bool == true && Self.playingCount(st) == 1)
            try await app.menu(["View", "Pause"])
            try await app.waitUntil("paused") { !Self.preview($0).playing }

            // ---- a WAV ----
            try await Self.select(app, fx, "tone.wav")
            p = Self.preview(try await app.state())
            #expect(p.rows["Codecs"] == "PCM" && p.media["presentation"].string == "audio")
            try await app.menu(["View", "Play"])
            try await app.waitUntil("the WAV plays") { Self.preview($0).playing && Self.preview($0).time > 0.2 }
            st = try await app.state()
            #expect(Self.playingCount(st) == 1, "the AIFF was paused when the selection moved on: only this one plays")

            // ---- an M4A with title, artist, album and a cover ----
            try await Self.select(app, fx, "song.m4a")
            p = Self.preview(try await app.state())
            #expect(p.media["title"].string == "Test Tone" && p.media["artist"].string == "Sine Wave" && p.media["album"].string == "Fixtures")
            #expect(p.media["hasArtwork"].bool == true, "the cover from the file's tags")
            #expect(p.rows["Codecs"] == "AAC" && p.rows["Duration"] == "0:03")
            #expect(Self.playingCount(try await app.state()) == 0, "the WAV stopped when this file was selected")
            let els = try await app.elements()
            for line in ["Test Tone", "Sine Wave", "Fixtures"] {
                #expect(els.contains { $0.role == "AXStaticText" && $0.value == line }, "on screen: \(line)")
            }
            let cover = els.first { $0.role == "AXImage" && $0.label == "Cover art" }
            #expect(cover != nil && abs(Double(cover?.frame.width ?? 0) - 128) <= 2 && abs(Double(cover?.frame.height ?? 0) - 128) <= 2, "and the cover, 128 pt: \(String(describing: cover?.frame))")

            // ---- an M4A without any tags: just the note ----
            try await Self.select(app, fx, "plain.m4a")
            p = Self.preview(try await app.state())
            #expect(p.media["title"].isNull && p.media["hasArtwork"].bool == false)
            let plain = try await app.elements()
            #expect(!plain.contains { $0.role == "AXStaticText" && ["Test Tone", "Sine Wave", "Fixtures"].contains($0.value) }, "no tags of the previous file are left")
        }
    }

    @Test("MP3 with ID3 tags and a cover, a bare AAC stream and FLAC play too")
    func moreAudioFormats() async throws {
        let fx = try await Self.makeFolder()
        defer { fx.delete() }
        try P6MediaFixtures.mp3(
            at: URL(fileURLWithPath: fx.path("song.mp3")), title: "Silent Night", artist: "Nobody", album: "Frames", cover: P6MediaFixtures.cover())
        try P6MediaFixtures.mp3(at: URL(fileURLWithPath: fx.path("plain.mp3")))
        try P6MediaFixtures.tone(at: URL(fileURLWithPath: fx.path("tone.aac")), seconds: 2, sampleRate: 44100)
        try P6MediaFixtures.tone(at: URL(fileURLWithPath: fx.path("tone.flac")), seconds: 2, sampleRate: 44100)
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // ---- an MP3: the tags and the cover come from its ID3 header ----
            try await Self.select(app, fx, "song.mp3")
            var p = Self.preview(try await app.state())
            #expect(p.subtitle.hasPrefix("MP3 audio · "), "\(p.subtitle)")
            #expect(p.media["presentation"].string == "audio")
            #expect(p.media["title"].string == "Silent Night" && p.media["artist"].string == "Nobody" && p.media["album"].string == "Frames")
            #expect(p.media["hasArtwork"].bool == true, "the cover from the ID3 tag")
            #expect(p.rows["Duration"] == "0:02" && p.rows["Codecs"] == "MP3", "\(p.rows)")
            let els = try await app.elements()
            for line in ["Silent Night", "Nobody", "Frames"] {
                #expect(els.contains { $0.role == "AXStaticText" && $0.value == line }, "on screen: \(line)")
            }
            #expect(els.contains { $0.role == "AXImage" && $0.label == "Cover art" }, "and the cover")
            try await app.menu(["View", "Play"])
            try await app.waitUntil("the MP3 plays") { Self.preview($0).playing && Self.preview($0).time > 0.2 }
            #expect(Self.preview(try await app.state()).media["muted"].bool == true)

            // ---- an MP3 with no tag at all: the note, the length ----
            try await Self.select(app, fx, "plain.mp3")
            p = Self.preview(try await app.state())
            #expect(p.media["title"].isNull && p.media["hasArtwork"].bool == false && p.rows["Duration"] == "0:02")
            #expect(Self.playingCount(try await app.state()) == 0, "the other MP3 stopped")

            // ---- a bare AAC stream and a FLAC ----
            for (name, codec) in [("tone.aac", "AAC"), ("tone.flac", "FLAC")] {
                try await Self.select(app, fx, name)
                p = Self.preview(try await app.state())
                #expect(p.media["presentation"].string == "audio" && p.rows["Codecs"] == codec && p.rows["Duration"] == "0:02", "\(name): \(p.rows)")
                try await app.menu(["View", "Play"])
                try await app.waitUntil("\(name) plays") { Self.preview($0).playing && Self.preview($0).time > 0.2 }
                try await app.menu(["View", "Pause"])
                try await app.waitUntil("\(name) pauses") { !Self.preview($0).playing }
            }
        }
    }

    // MARK: files that cannot be played

    @Test("a broken, a truncated, an empty, a trackless and an unsupported file say so in plain words; the pane still offers Open")
    func brokenFiles() async throws {
        let fx = try await Self.makeFolder(extra: [
            "broken.mp4": "this is not a movie", "broken.mp3": "nor is this a song", "empty.mov": .data(Data()),
        ])
        defer { fx.delete() }
        try P6MediaFixtures.truncated(URL(fileURLWithPath: fx.path("clip.mp4")), to: URL(fileURLWithPath: fx.path("truncated.mp4")))
        try P6MediaFixtures.movieWithoutTracks(at: URL(fileURLWithPath: fx.path("nothing.mp4")))  // opens, but holds nothing to play
        try P6MediaFixtures.matroskaStub(at: URL(fileURLWithPath: fx.path("unsupported.mkv")))  // a format macOS does not read
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            for name in ["broken.mp4", "truncated.mp4", "empty.mov", "nothing.mp4", "unsupported.mkv"] {
                try await Self.select(app, fx, name, until: "failed")
                let p = Self.preview(try await app.state())
                #expect(p.media["message"].string?.hasPrefix("This video can’t be played") == true, "\(name): \(p.media["message"])")
                #expect(p.media["player"]["hidden"].bool == true && p.media["playing"].bool == false)
                #expect(p.rowLabels == ["Created", "Modified", "Where"], "\(name): nothing is claimed about a file that cannot be read: \(p.rowLabels)")
                #expect(p.json["actions"].strings.contains("preview.open"), "Open is still there")
                let onScreen = try await app.elements().contains { $0.role == "AXStaticText" && $0.value.hasPrefix("This video can’t be played") }
                #expect(onScreen, "\(name): the message is on screen")
                let play = try await app.menu(["View", "Play"], perform: false)
                #expect(play.found && !play.enabled, "nothing to play")
            }
            try await Self.select(app, fx, "broken.mp3", until: "failed")
            let p = Self.preview(try await app.state())
            #expect(p.media["message"].string?.hasPrefix("This audio can’t be played") == true, "\(p.media["message"])")
            // and a good file after a bad one is fine
            try await Self.select(app, fx, "clip.mp4")
            #expect(Self.preview(try await app.state()).media["message"].string == "")
        }
    }

    // MARK: a huge file

    @Test("a movie of 3 GB is probed and drawn without being read: it streams")
    func hugeFile() async throws {
        let fx = try await Self.makeFolder()
        defer { fx.delete() }
        try P6MediaFixtures.huge(URL(fileURLWithPath: fx.path("clip.mp4")), to: URL(fileURLWithPath: fx.path("huge.mp4")), gigabytes: 3)
        let size = (try? FileManager.default.attributesOfItem(atPath: fx.path("huge.mp4"))[.size] as? Int) ?? 0
        #expect(size > 3_000_000_000, "the fixture is 3 GB long (sparse on disk): \(size)")
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.select(app, fx, "clip.mp4")
            let before = try await app.state().feature("preview-media")["residentMB"].double ?? 0
            let started = Date()
            try await app.click(identifier: Self.entry(fx, "huge.mp4"))
            var peak = before
            var done = false
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline, !done {
                let state = try await app.state()
                peak = max(peak, state.feature("preview-media")["residentMB"].double ?? 0)
                let p = Self.preview(state)
                done = p.title == "huge.mp4" && p.phase == "ready" && p.media["posterVisible"].bool == true
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(done, "the poster of a 3 GB movie is drawn")
            #expect(Date().timeIntervalSince(started) < 10, "and quickly")
            let p = Self.preview(try await app.state())
            #expect(p.subtitle.hasPrefix("MPEG-4 movie · 3") && p.subtitle.hasSuffix(" GB"), "\(p.subtitle)")
            #expect(p.media["dimensions"].string == "640 × 360" && p.media["durationText"].string == "0:02")
            #expect(peak < before + 200, "3 GB must not be read into this app: \(before) → \(peak) MB")
            // it plays from its start without reading the rest
            try await app.menu(["View", "Play"])
            try await app.waitUntil("it plays") { Self.preview($0).playing && Self.preview($0).time > 0.15 }
            #expect((try await app.state().feature("preview-media")["residentMB"].double ?? 0) < before + 200)
        }
    }

    // MARK: stepping through a folder of movies

    @Test("arrowing through videos faster than they are read: the ones stepped past are cancelled, only the last one is drawn, no player is left behind")
    func fastArrowing() async throws {
        let fx = try Fixture.make(["clip-00.mp4": "to be replaced"])
        defer { fx.delete() }
        try await P6MediaFixtures.video(at: URL(fileURLWithPath: fx.path("clip-00.mp4")), seconds: 1)
        for index in 1..<30 {
            try FileManager.default.copyItem(atPath: fx.path("clip-00.mp4"), toPath: fx.path(String(format: "clip-%02d.mp4", index)))
        }
        // every probe waits 400 ms once it has its slot: far slower than the arrow key
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_PREVIEW_DELAY_MS": "400"]) { app in
            try await app.waitUntil("the folder is listed") { $0.pane.visibleNames.count == 30 }
            try await Self.select(app, fx, "clip-00.mp4")
            let started = Date()
            for _ in 1..<30 { try await app.key("down") }
            let elapsed = Date().timeIntervalSince(started)
            try await app.waitUntil(timeout: 15, "the last video is drawn") {
                let p = Self.preview($0)
                return p.title == "clip-29.mp4" && p.phase == "ready" && p.media["posterVisible"].bool == true
            }
            try await app.waitUntil("the players stepped past are gone") { $0.feature("preview-media")["live"].int == 1 }
            let media = try await app.state().feature("preview-media")
            let stats = media["probe"]
            let probed = stats["probed"].int ?? -1, peak = stats["peakInFlight"].int ?? -1
            #expect(probed >= 2 && probed <= 4, "the first and the last file, not the 28 in between: \(stats)")
            #expect(peak >= 1 && peak <= 2, "never more than two files read at once: \(stats)")
            #expect((stats["cancelled"].int ?? 0) + probed == (stats["requests"].int ?? -1), "every other request was cancelled: \(stats)")
            #expect(stats["inFlight"].int == 0 && media["probing"].int == 0 && media["playing"].int == 0)
            // the main thread answered every arrow key at once, it never waited for a file to be read
            #expect(elapsed < 29 * 0.4, "29 arrow keys took \(elapsed) s")
        }
    }

    // MARK: nothing keeps playing in the background

    /// Start `name` playing in the focused window and wait for it to run.
    static func startPlaying(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String) async throws {
        try await select(app, fx, name)
        try await app.menu(["View", "Play"])
        try await app.waitUntil("\(name) plays") { Self.preview($0).playing && Self.preview($0).time > 0.05 }
        let count = Self.playingCount(try await app.state())
        #expect(count == 1, "one player plays")
    }

    /// A real click on the player's own play button, once the poster says AVKit has laid the player out.
    static func clickPlay(_ app: SuperExplorerApp) async throws {
        try await app.waitUntil("the poster is on") { Self.preview($0).media["posterVisible"].bool == true }
        try await app.click(label: "play", role: "AXCheckBox")
        try await app.waitUntil("it plays") { Self.preview($0).playing }
    }

    static func waitForSilence(_ app: SuperExplorerApp, _ why: String) async throws {
        try await app.waitUntil(why) { Self.playingCount($0) == 0 }
    }

    @Test("playback stops when the selection changes, the pane is put away, the app hides, a tab or a window goes")
    func lifecycle() async throws {
        let fx = try await Self.makeFolder()
        try P6MediaFixtures.tone(at: URL(fileURLWithPath: fx.path("long.wav")), seconds: 20)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // ---- another selection: a file, a media file, nothing ----
            try await Self.startPlaying(app, fx, "long.wav")
            try await app.click(identifier: Self.entry(fx, "notes.txt"))
            try await Self.waitForSilence(app, "selecting a text file stops the audio")
            try await app.waitUntil("the player is gone") { $0.feature("preview-media")["live"].int == 0 }

            try await Self.startPlaying(app, fx, "long.wav")
            try await Self.select(app, fx, "clip.mp4")
            try await Self.waitForSilence(app, "selecting another media file stops the audio")
            var p = Self.preview(try await app.state())
            #expect(!p.playing && p.time == 0, "the new file starts at 0:00, paused")

            try await Self.startPlaying(app, fx, "long.wav")
            try await app.key("cmd+a")
            try await app.waitUntil("several items are selected") { Self.preview($0).json["target"].string == "multiple" }
            try await Self.waitForSilence(app, "a selection of several items stops the audio")

            // ---- the pane put away (⇧⌘P) ----
            try await app.click(identifier: Self.entry(fx, "long.wav"))
            try await app.waitUntil("long.wav is previewed") { Self.preview($0).title == "long.wav" && Self.preview($0).phase == "ready" }
            try await app.menu(["View", "Play"])
            try await app.waitUntil("plays") { Self.preview($0).playing && Self.preview($0).time > 0.05 }
            try await app.key("cmd+shift+p")
            try await app.waitUntil("the pane is gone") { !Self.preview($0).json["shown"].bool! }
            try await Self.waitForSilence(app, "hiding the preview pane stops the audio")
            try await app.key("cmd+shift+p")
            try await app.waitUntil("the pane is back") { Self.preview($0).json["shown"].bool == true && Self.preview($0).phase == "ready" }
            p = Self.preview(try await app.state())
            #expect(!p.playing && p.time == 0, "back with a fresh player: paused, at 0:00 (\(p.time))")
            #expect(try await app.state().feature("preview-media")["live"].int == 1, "and the one that played is gone")

            // ---- the app hides ----
            try await app.menu(["View", "Play"])
            try await app.waitUntil("plays again") { Self.preview($0).playing }
            #expect(try await app.command("preview.media.test.app-hide"))
            try await Self.waitForSilence(app, "hiding the app stops the audio")

            // ---- a tab that is not showing ----
            try await app.menu(["View", "Play"])
            try await app.waitUntil("plays once more") { Self.preview($0).playing }
            try await app.key("cmd+t")
            try await app.waitUntil("a second tab") { $0.windows.count == 1 && $0.windows[0].tabs.count == 2 }
            try await Self.waitForSilence(app, "switching to another tab stops the audio")

            // ---- a window that closes ----
            try await app.key("cmd+w")  // the new tab goes
            try await app.waitUntil("back to one tab") { $0.windows.count == 1 && $0.windows[0].tabs.count == 1 }
            try await app.waitUntil("long.wav is previewed again") { Self.preview($0).title == "long.wav" && Self.preview($0).phase == "ready" }
            try await app.menu(["View", "Play"])
            try await app.waitUntil("plays in window 0") { Self.preview($0).playing }
            try await app.key("cmd+n")
            try await app.waitUntil("a second window") { $0.windows.count == 2 }
            let both = try await app.state()
            #expect(Self.playingCount(both) == 1, "a window that is still open plays on")
            try await app.key("cmd+shift+w", window: 0)
            try await app.waitUntil("window 0 is gone") { $0.windows.count == 1 }
            try await Self.waitForSilence(app, "closing the window stops its audio")
            try await app.waitUntil("its player is gone") { $0.feature("preview-media")["live"].int == 0 }
        }
    }

    // MARK: with the rest of the app

    @Test("one player sounds at a time: pressing play in another window pauses the first")
    func onePlayerAtATime() async throws {
        let fx = try await Self.makeFolder()
        try P6MediaFixtures.tone(at: URL(fileURLWithPath: fx.path("long.wav")), seconds: 20)
        defer { fx.delete() }
        // the fixture is the home folder too, so the new window shows it
        try await SuperExplorerApp.withApp(startPath: fx.path, home: fx.path) { app in
            try await Self.startPlaying(app, fx, "long.wav")
            try await app.key("cmd+n")
            try await app.waitUntil("a second window") { $0.windows.count == 2 }
            #expect(Self.playingCount(try await app.state()) == 1, "opening a window stops nothing")
            try await app.waitUntil("the second window shows the fixture") { $0.pane.path == fx.path && $0.pane.visibleNames.contains("tone.wav") }
            try await app.click(identifier: Self.entry(fx, "tone.wav"))
            try await app.waitUntil("its player is ready") { $0.feature("preview-media")["live"].int == 2 && Self.preview($0).title == "tone.wav" && Self.preview($0).phase == "ready" }
            try await app.menu(["View", "Play"])
            try await app.waitUntil("the second player plays, the first is paused") {
                Self.playingCount($0) == 1 && Self.preview($0).playing && Self.preview($0).title == "tone.wav"
            }
        }
    }

    @Test("the pane put away, or the file rewritten on disk, while the player has the keyboard: the file list gets it back")
    func theKeyboardComesBackFromThePlayer() async throws {
        let fx = try await Self.makeFolder()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // ---- ⇧⌘P: the pane and its player go ----
            try await Self.select(app, fx, "clip.mp4")
            try await Self.clickPlay(app)  // the player has the keyboard now
            try await app.key("cmd+shift+p")
            try await app.waitUntil("the pane is gone") { Self.preview($0).json["shown"].bool == false }
            try await Task.sleep(for: .milliseconds(200))  // the keyboard is handed back a turn later
            try await app.key("down")
            try await app.waitUntil("the arrow moves the selection") { $0.pane.selectedNames == ["notes.txt"] }
            try await app.key("cmd+shift+p")
            try await app.waitUntil("the pane is back") { Self.preview($0).json["shown"].bool == true }

            // ---- the file is rewritten: the player is taken out to read it again ----
            try await Self.select(app, fx, "clip.mp4")
            try await Self.clickPlay(app)
            // The folder watch is FSEvents, which a busy Mac delivers many seconds late (13 s measured outside the app): write
            // again until the pane has read the file.
            for attempt in 0..<12 where Self.preview(try await app.state()).phase != "failed" {
                try fx.write("clip.mp4", "this is not a movie any more" + String(repeating: ".", count: attempt))
                _ = try? await app.waitUntil(timeout: 8, "the pane reads the file again") { Self.preview($0).phase == "failed" }
            }
            try await app.waitUntil("it says it cannot be played") { Self.preview($0).phase == "failed" && !Self.preview($0).playing }
            #expect(try await app.state().pane.selectedNames == ["clip.mp4"])
            try await Task.sleep(for: .milliseconds(200))  // the keyboard is handed back a turn later
            try await app.key("down")
            try await app.waitUntil("the arrow moves the selection") { $0.pane.selectedNames == ["notes.txt"] }
        }
    }

    @Test("in a split tab the player follows the active pane: one player, gone when the pane shows something else")
    func splitView() async throws {
        let fx = try await Self.makeFolder()
        try P6MediaFixtures.tone(at: URL(fileURLWithPath: fx.path("long.wav")), seconds: 20)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.startPlaying(app, fx, "long.wav")
            // the new pane is a copy with nothing selected; the active pane stays the one that plays
            try await app.menu(["View", "Split", "Split Right"])
            try await SplitViewTests.waitForLayout(app, "right", panes: 2)
            #expect(Self.preview(try await app.state()).title == "long.wav")

            try await app.key("cmd+opt+2")
            try await app.waitUntil("pane 2 is active and has no player") { $0.feature("preview-media")["live"].int == 0 }
            #expect(Self.playingCount(try await app.state()) == 0, "the pane no longer shows the file")
            try await app.key("cmd+opt+1")
            try await app.waitUntil("back in pane 1") { Self.preview($0).title == "long.wav" && Self.preview($0).phase == "ready" }
            var state = try await app.state()
            #expect(!Self.preview(state).playing && state.feature("preview-media")["live"].int == 1)

            // four panes: the pane takes its compact width, and the player stays inside it
            try await app.menu(["View", "Split", "Four Panes"])
            try await SplitViewTests.waitForLayout(app, "quad", panes: 4)
            try await app.waitUntil("the compact pane") { Self.preview($0).width < 280 && Self.preview($0).width > 0 }
            for name in ["long.wav", "clip.mp4"] {
                try await SplitViewTests.click(app, fx.path(name), inPane: 1)
                try await app.waitUntil("\(name) is previewed") { Self.preview($0).title == name && Self.preview($0).phase == "ready" }
                try await Task.sleep(for: .milliseconds(300))
                state = try await app.state()
                let media = Self.preview(state).media
                let player = media["player"]["width"].double ?? 0, stage = media["stage"]["width"].double ?? 0
                #expect(player > 0 && player <= stage + 0.5 && stage <= Self.preview(state).width - 31, "\(name): player \(player), stage \(stage), pane \(Self.preview(state).width)")
                #expect(state.feature("preview-media")["live"].int == 1, "one player for the one preview pane")
            }
        }
    }

    // MARK: Space, Quick Look and the player

    @Test("Space in the file list is Quick Look's, as in Finder; Space in the player plays and pauses it", .needsAwakeDisplay)
    func spaceKeepsItsMeaning() async throws {
        let fx = try await Self.makeFolder()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.select(app, fx, "clip.mp4")
            // the keyboard is in the list: Space opens Quick Look, the pane's player is left alone
            try await app.key("space")
            try await app.waitUntil("Quick Look opens") { $0.feature("quicklook")["visible"].bool == true }
            var p = Self.preview(try await app.state())
            #expect(!p.playing, "the pane's player did not start")
            try await app.key("space")
            try await app.waitUntil("Quick Look closes") { $0.feature("quicklook")["visible"].bool == false }

            // a click on the player's own button gives it the keyboard: Space is then its own
            try await app.click(label: "play", role: "AXCheckBox")
            try await app.waitUntil("it plays") { Self.preview($0).playing }
            #expect(try await app.key("space") == "responder", "the player has the keyboard, so Space is not the router's (Quick Look)")
            try await app.waitUntil("Space paused it") { !Self.preview($0).playing }
            p = Self.preview(try await app.state())
            let ql = try await app.state().feature("quicklook")["visible"].bool
            #expect(ql == false, "and it did not open Quick Look")
            try await app.key("space")
            try await app.waitUntil("Space plays it again") { Self.preview($0).playing }
        }
    }

    @Test("Quick Look opening pauses the pane's player", .needsAwakeDisplay)
    func quickLookPausesThePlayer() async throws {
        let fx = try Fixture.make(["notes.txt": "plain notes"])
        defer { fx.delete() }
        // a silent clip (no sound track): Quick Look starts a movie by itself
        try await P6MediaFixtures.video(at: URL(fileURLWithPath: fx.path("silent.mp4")), seconds: 20)
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.startPlaying(app, fx, "silent.mp4")
            try await app.menu(["File", "Quick Look “silent.mp4”"])
            try await app.waitUntil("Quick Look opens") { $0.feature("quicklook")["visible"].bool == true }
            try await Self.waitForSilence(app, "Quick Look takes over")
            try await app.key("cmd+y")
            try await app.waitUntil("Quick Look closes") { $0.feature("quicklook")["visible"].bool == false }
            #expect(Self.playingCount(try await app.state()) == 0, "and the pane's player stays paused")
        }
    }

    // MARK: sound on hover

    static func userData() throws -> String {
        let url = URL(fileURLWithPath: "/private/tmp/se-ud-\(UUID().uuidString.lowercased().prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }

    static func settings(_ userData: String) -> [String: Any] {
        let url = URL(fileURLWithPath: userData).appendingPathComponent("settings/preview-media.json")
        return (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any] ?? [:]
    }

    @Test("Sound on Hover is opt-in: off, a video is as loud as the user left it; on, it is silent until the pointer is over it")
    func soundOnHover() async throws {
        let fx = try await Self.makeFolder()
        let ud = try Self.userData()
        defer { fx.delete(); try? FileManager.default.removeItem(atPath: ud) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: ud) { app in
            try await Self.select(app, fx, "clip.mp4")
            var p = Self.preview(try await app.state())
            #expect(p.media["soundOnHover"].bool == false && p.media["wantsSound"].bool == true, "off by default: nothing is silenced")
            #expect(p.media["hint"].string == "")
            var line = try await app.menu(["View", "Sound on Hover"], perform: false)
            #expect(line.found && line.enabled && !line.checked, "View ▸ Sound on Hover is there, enabled and unticked")

            // on
            try await app.menu(["View", "Sound on Hover"])
            try await app.waitUntil("it is on") { Self.preview($0).media["soundOnHover"].bool == true }
            p = Self.preview(try await app.state())
            #expect(p.media["wantsSound"].bool == false, "the pointer is elsewhere: silent")
            #expect(p.media["hint"].string == "Sound on hover", "the player says so")
            line = try await app.menu(["View", "Sound on Hover"], perform: false)
            #expect(line.checked, "ticked")
            #expect(Self.settings(ud)["soundOnHover"] as? Bool == true, "remembered: \(Self.settings(ud))")
            let on = try await app.elements()
            #expect(on.contains { $0.role == "AXStaticText" && $0.value == "Sound on hover" }, "and says it on screen")

            // the pointer enters the video while it plays, and leaves it
            try await app.menu(["View", "Play"])
            try await app.waitUntil("it plays") { Self.preview($0).playing }
            try await app.waitUntil("still silent") { Self.preview($0).media["wantsSound"].bool == false }
            #expect(try await app.command("preview.media.test.hover-in"))
            try await app.waitUntil("sound while the pointer is over it") { Self.preview($0).media["wantsSound"].bool == true }
            #expect(Self.preview(try await app.state()).media["hovering"].bool == true)
            #expect(try await app.command("preview.media.test.hover-out"))
            try await app.waitUntil("silent again") { Self.preview($0).media["wantsSound"].bool == false }
            try await app.menu(["View", "Pause"])

            // sound is a video's business: a song is as loud as ever
            try await Self.select(app, fx, "tone.aiff")
            p = Self.preview(try await app.state())
            #expect(p.media["wantsSound"].bool == true && p.media["hint"].string == "", "audio is not silenced by the preference")
        }
        // a new launch remembers it
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: ud) { app in
            try await Self.select(app, fx, "clip.mp4")
            let p = Self.preview(try await app.state())
            #expect(p.media["soundOnHover"].bool == true && p.media["wantsSound"].bool == false, "still on after a relaunch")
            try await app.menu(["View", "Sound on Hover"])
            try await app.waitUntil("off again") { Self.preview($0).media["soundOnHover"].bool == false }
            #expect(Self.preview(try await app.state()).media["wantsSound"].bool == true)
            #expect(Self.settings(ud)["soundOnHover"] as? Bool == false)
        }
    }

    // MARK: the look

    @Test("light mode: a video, an audio file with its cover, and a file that cannot be played")
    func lightScreenshots() async throws { try await screenshotRun(.light, suffix: "") }

    @Test("dark mode: the same three")
    func darkScreenshots() async throws { try await screenshotRun(.dark, suffix: "-dark") }

    private func screenshotRun(_ appearance: Appearance, suffix: String) async throws {
        let fx = try await Self.makeFolder(extra: ["broken.mp4": "this is not a movie"])
        let home = try Fixture.makeHome(["Projects": .folder])
        defer { fx.delete(); home.delete() }
        try await P6MediaFixtures.taggedM4A(
            at: URL(fileURLWithPath: fx.path("song.m4a")), title: "Test Tone", artist: "Sine Wave", album: "Fixtures", cover: P6MediaFixtures.cover())
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, appearance: appearance) { app in
            try await Self.select(app, fx, "clip.mp4")
            try await app.waitUntil("the poster is on") { Self.preview($0).media["posterVisible"].bool == true }
            try await Task.sleep(for: .milliseconds(400))
            var file = try await P1_PreviewPaneTests.shoot(app, "P6-preview-video\(suffix)")
            #expect(((try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0) > 20_000, "\(file.path) looks empty")

            try await Self.select(app, fx, "song.m4a")
            try await Task.sleep(for: .milliseconds(400))
            file = try await P1_PreviewPaneTests.shoot(app, "P6-preview-audio\(suffix)")
            #expect(((try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0) > 20_000, "\(file.path) looks empty")

            try await Self.select(app, fx, "broken.mp4", until: "failed")
            try await Task.sleep(for: .milliseconds(300))
            _ = try await P1_PreviewPaneTests.shoot(app, "P6-preview-broken\(suffix)")
        }
    }
}
