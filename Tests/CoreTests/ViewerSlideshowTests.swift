import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Slideshow and trimmed copies (X18)")
struct ViewerSlideshowTests {
    @Test func theShowMovesOnAndStartsOver() {
        #expect(Slideshow.next(after: 0, count: 3) == 1)
        #expect(Slideshow.next(after: 2, count: 3) == 0, "after the last item it starts over")
        #expect(Slideshow.next(after: 0, count: 1) == nil, "one item has nowhere to go")
        #expect(Slideshow.next(after: 0, count: 0) == nil)
    }

    @Test func reduceMotionTakesTheCrossFadeAway() {
        #expect(Slideshow.transition(reduceMotion: true) == .none)
        #expect(Slideshow.transition(reduceMotion: false) == .crossFade)
    }

    @Test func aVideoThatPlaysIsWaitedForToItsEnd() {
        #expect(Slideshow.wait(isVideo: false, canPlay: false) == .interval(3))
        #expect(Slideshow.wait(isVideo: true, canPlay: true) == .videoEnd)
        #expect(Slideshow.wait(isVideo: true, canPlay: false) == .interval(3), "a video that cannot play is a picture for the clock")
    }

    @Test func theIntervalCanBeShortenedByATestOnly() {
        #expect(Slideshow.interval(overrideMilliseconds: nil) == 3)
        #expect(Slideshow.interval(overrideMilliseconds: "250") == 0.25)
        #expect(Slideshow.interval(overrideMilliseconds: "abc") == 3)
        #expect(Slideshow.interval(overrideMilliseconds: "0") == 3)
    }

    @Test func aTrimmedCopyIsNamedNextToTheOriginal() {
        #expect(VideoTrim.copyName(for: "clip.mov", n: 1) == "clip (trimmed).mov")
        #expect(VideoTrim.copyName(for: "clip.mov", n: 2) == "clip (trimmed) 2.mov")
        #expect(VideoTrim.copyName(for: "a.b.mp4", n: 1) == "a.b (trimmed).mp4")
        #expect(VideoTrim.copyName(for: "clip", n: 1) == "clip (trimmed)")
    }

    @Test func onlyARealTrimIsWorthExporting() {
        #expect(VideoTrim.isUseful(start: 1, end: 3, duration: 4))
        #expect(VideoTrim.isUseful(start: 0, end: 2, duration: 4))
        #expect(!VideoTrim.isUseful(start: 0, end: 4, duration: 4), "the whole clip is not a trim")
        #expect(!VideoTrim.isUseful(start: 1, end: 1.05, duration: 4), "too short")
        #expect(!VideoTrim.isUseful(start: 0, end: 1, duration: 0))
        #expect(!VideoTrim.isUseful(start: .nan, end: 1, duration: 4))
    }

    @Test func aTrimmedCopyTakesTheFirstFreeNameAndNeverReplaces() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("se-trim-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let original = dir.appendingPathComponent("clip.mov")
        try Data("original".utf8).write(to: original)
        try Data("taken".utf8).write(to: dir.appendingPathComponent("clip (trimmed).mov"))
        let temp = dir.appendingPathComponent("work.tmp")
        try Data("new".utf8).write(to: temp)
        let placed = try VideoTrim.place(temp, nextTo: original)
        #expect(placed.lastPathComponent == "clip (trimmed) 2.mov")
        #expect(try String(contentsOf: dir.appendingPathComponent("clip (trimmed).mov"), encoding: .utf8) == "taken")
        #expect(try String(contentsOf: original, encoding: .utf8) == "original")
        #expect(try String(contentsOf: placed, encoding: .utf8) == "new")
        #expect(!FileManager.default.fileExists(atPath: temp.path))
    }
}
