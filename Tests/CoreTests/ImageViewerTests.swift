import Foundation
import SuperExplorerCore
import Testing

@Suite("X17 · Picture viewer rules")
struct ImageViewerTests {
    func url(_ name: String) -> URL { URL(fileURLWithPath: "/p/\(name)") }
    func urls(_ names: String...) -> [URL] { names.map(url) }
    func entry(_ name: String, folder: Bool = false, type: String? = nil) -> FileEntry {
        FileEntry(url: url(name), isDirectory: folder, contentTypeIdentifier: type)
    }

    // MARK: which files are pictures

    @Test("pictures are image files; PDFs, text, folders and packages are skipped")
    func whichFilesArePictures() {
        let entries = [
            entry("a.png", type: "public.png"), entry("b.pdf", type: "com.adobe.pdf"), entry("c.txt", type: "public.plain-text"),
            entry("Sub", folder: true), entry("d.JPG", type: "public.jpeg"), entry("e.heic"), entry("movie.mp4", type: "public.mpeg-4"),
            entry("f.jpg", folder: true),
        ]
        #expect(PictureKinds.pictures(in: entries) == urls("a.png", "d.JPG", "e.heic"))
        #expect(PictureKinds.isPicture(url: url("x.png")) && PictureKinds.isPicture(url: url("x.jpeg")) && PictureKinds.isPicture(url: url("x.svg")))
        #expect(!PictureKinds.isPicture(url: url("x.pdf")) && !PictureKinds.isPicture(url: url("x.txt")) && !PictureKinds.isPicture(url: url("noext")))
    }

    @Test("the viewer's items are pictures and videos, interleaved in the pane's order; audio, PDFs, text, .ts, a small .mts and playlists are skipped")
    func pictureOrVideo() {
        func e(_ name: String, _ type: String?, size: Int64? = nil, folder: Bool = false) -> FileEntry {
            FileEntry(url: url(name), isDirectory: folder, size: size, contentTypeIdentifier: type)
        }
        let entries = [
            e("a.png", "public.png"), e("clip.mp4", "public.mpeg-4"), e("raw.cr2", "com.canon.cr2-raw-image"), e("song.mp3", "public.mp3"),
            e("doc.pdf", "com.adobe.pdf"), e("app.ts", "public.mpeg-2-transport-stream"), e("mod.mts", nil, size: 900), e("cam.mts", nil, size: 5_000_000),
            e("list.m3u", "public.m3u-playlist"), e("movie.mov", "com.apple.quicktime-movie"), e("broken.mkv", nil), e("Folder.mov", nil, folder: true),
            e("x.webp", "org.webmproject.webp"), e("notes.txt", "public.plain-text"),
        ]
        #expect(ViewerKinds.items(in: entries) == urls("a.png", "clip.mp4", "raw.cr2", "cam.mts", "movie.mov", "broken.mkv", "x.webp"))
        #expect(ViewerKinds.kind(of: entries[0]) == .picture && ViewerKinds.kind(of: entries[1]) == .video)
        #expect(ViewerKinds.kind(url: url("a.HEIC")) == .picture && ViewerKinds.kind(url: url("v.MOV")) == .video && ViewerKinds.kind(url: url("v.m4v")) == .video)
        #expect(ViewerKinds.kind(url: url("s.mp3")) == nil && ViewerKinds.kind(url: url("t.ts")) == nil && ViewerKinds.kind(url: url("p.pdf")) == nil)
        #expect(ViewerKinds.kind(url: url("t.mts"), size: 100) == nil && ViewerKinds.kind(url: url("t.mts"), size: 3_000_000) == .video)
        #expect(ViewerKinds.kind(url: url("noext")) == nil)
    }

    @Test("a video's duration badge is its length in whole seconds; no badge when the length is unknown")
    func durationBadge() {
        #expect(ViewerKinds.durationBadge(1.97) == "0:02" && ViewerKinds.durationBadge(62) == "1:02")
        #expect(ViewerKinds.durationBadge(nil) == nil && ViewerKinds.durationBadge(0) == nil && ViewerKinds.durationBadge(.infinity) == nil)
    }

    // MARK: opening

    @Test("one picture opened: every picture the pane shows, in the pane's order, on the one that was opened")
    func openingOne() throws {
        let seq = try #require(ImageSequence.opening(urls("c.png"), displayed: urls("b.png", "c.png", "a.png")))
        #expect(seq.items == urls("b.png", "c.png", "a.png"))
        #expect(seq.current == url("c.png") && seq.index == 1 && seq.positionLabel == "2 of 3")
    }

    @Test("several pictures opened: exactly those, in the pane's order, starting at the first of them")
    func openingSeveral() throws {
        let seq = try #require(ImageSequence.opening(urls("a.png", "c.png"), displayed: urls("c.png", "b.png", "a.png")))
        #expect(seq.items == urls("c.png", "a.png"))
        #expect(seq.current == url("c.png"))
    }

    @Test("a picture the pane does not show (an alias's original) is the one picture, or follows the others")
    func openingOutsideThePane() throws {
        let alone = try #require(ImageSequence.opening(urls("z.png"), displayed: urls("a.png")))
        #expect(alone.items == urls("z.png") && alone.positionLabel == "1 of 1")
        let mixed = try #require(ImageSequence.opening(urls("z.png", "a.png"), displayed: urls("a.png", "b.png")))
        #expect(mixed.items == urls("a.png", "z.png") && mixed.current == url("a.png"))
        #expect(ImageSequence.opening([], displayed: urls("a.png")) == nil)
    }

    // MARK: stepping

    @Test("stepping stops at both ends; Home and End jump; nothing wraps")
    func stepping() throws {
        var seq = try #require(ImageSequence(items: urls("a", "b", "c"), current: url("a")))
        #expect(!seq.canStepBack && seq.canStepForward)
        #expect(!seq.step(-1) && seq.index == 0)
        #expect(seq.step(1) && seq.step(1) && seq.current == url("c"))
        #expect(!seq.step(1) && seq.index == 2 && !seq.canStepForward)
        #expect(seq.home() && seq.index == 0 && !seq.home())
        #expect(seq.end() && seq.index == 2 && !seq.end())
        #expect(seq.jump(to: url("b")) && seq.index == 1)
        #expect(!seq.jump(to: url("nope")) && seq.index == 1)
        #expect(seq.positionLabel == "2 of 3")
    }

    // MARK: the folder changes

    @Test("a picture that joins keeps the one on show; the position follows")
    func added() throws {
        var seq = try #require(ImageSequence(items: urls("b", "c"), current: url("c")))
        #expect(seq.apply(urls("a", "b", "c")) == .kept)
        #expect(seq.current == url("c") && seq.index == 2 && seq.count == 3)
        #expect(seq.apply(urls("a", "b", "c")) == .unchanged)
    }

    @Test("a picture that leaves another one's place changes nothing on screen")
    func removedElsewhere() throws {
        var seq = try #require(ImageSequence(items: urls("a", "b", "c"), current: url("b")))
        #expect(seq.apply(urls("b", "c")) == .kept)
        #expect(seq.current == url("b") && seq.index == 0)
    }

    @Test("the picture on show is deleted: the next one is shown, the previous one when it was the last")
    func shownOneDeleted() throws {
        var seq = try #require(ImageSequence(items: urls("a", "b", "c"), current: url("b")))
        #expect(seq.apply(urls("a", "c")) == .moved(to: url("c")))
        #expect(seq.index == 1 && seq.positionLabel == "2 of 2")
        #expect(seq.apply(urls("a")) == .moved(to: url("a")))
        var last = try #require(ImageSequence(items: urls("a", "b", "c"), current: url("c")))
        #expect(last.apply(urls("a", "b")) == .moved(to: url("b")))
    }

    @Test("a renamed picture stays on show under its new name; unknown renames count as a delete and an add")
    func renamed() throws {
        var seq = try #require(ImageSequence(items: urls("a", "b", "c"), current: url("b")))
        #expect(seq.apply(urls("a", "x", "c"), renames: [PathMove(from: url("b"), to: url("x"))]) == .kept)
        #expect(seq.current == url("x") && seq.index == 1)
        var other = try #require(ImageSequence(items: urls("a", "b", "c"), current: url("b")))
        #expect(other.apply(urls("a", "c", "y")) == .moved(to: url("c")))
    }

    @Test("every picture gone closes the viewer; one that is all that is left stays")
    func emptied() throws {
        var seq = try #require(ImageSequence(items: urls("a", "b"), current: url("a")))
        #expect(seq.apply([]) == .closed)
        #expect(seq.removing(where: { $0 == url("a") }) == .moved(to: url("b")))
        #expect(seq.items == urls("b"))
        #expect(seq.removing(where: { _ in true }) == .closed)
    }

    @Test("a fixed set loses only what is gone")
    func fixedSet() throws {
        var seq = try #require(ImageSequence(items: urls("a", "c", "e"), current: url("c")))
        #expect(seq.removing(where: { $0 == url("e") }) == .kept)
        #expect(seq.items == urls("a", "c") && seq.current == url("c"))
    }

    // MARK: decoding ahead

    @Test("the neighbour in the direction of travel is decoded first, then the other one; ends have one neighbour")
    func prefetch() throws {
        var seq = try #require(ImageSequence(items: urls("a", "b", "c"), current: url("b")))
        #expect(seq.prefetch(lastDelta: 1) == urls("c", "a"))
        #expect(seq.prefetch(lastDelta: -1) == urls("a", "c"))
        seq.home()
        #expect(seq.prefetch(lastDelta: -1) == urls("b"))
        seq.end()
        #expect(seq.prefetch() == urls("b"))
    }

    // MARK: the window

    @Test("the window opens at the picture's size when it fits, else cut to the screen; never below the minimum")
    func windowSize() {
        let screen = CGSize(width: 1600, height: 1000)
        // a picture narrower than the minimum gets the minimum width (X18: the toolbar of tools needs the room)
        #expect(ImageViewerLayout.contentSize(picture: CGSize(width: 1100, height: 600), screen: screen) == CGSize(width: 1100, height: 600))
        #expect(ImageViewerLayout.contentSize(picture: CGSize(width: 800, height: 600), screen: screen) == CGSize(width: 980, height: 600))
        let big = ImageViewerLayout.contentSize(picture: CGSize(width: 4000, height: 3000), screen: screen)
        #expect(big.width <= 1280 && big.height <= 800 && abs(big.width / big.height - 4.0 / 3.0) < 0.02)
        #expect(ImageViewerLayout.contentSize(picture: CGSize(width: 40, height: 40), screen: screen) == ImageViewerLayout.minContentSize)
        // room for the filmstrip is kept out of the picture's share
        let withStrip = ImageViewerLayout.contentSize(picture: CGSize(width: 4000, height: 3000), screen: screen, reservedHeight: 90)
        #expect(withStrip.height <= 800 && withStrip.width < big.width + 1)
        #expect(ImageViewerLayout.contentSize(picture: nil, screen: screen).width > 0)
    }

    @Test("the viewer's first decode pass is the bigger one; a picture under twice its size is decoded once")
    func decodePlan() {
        #expect(ImageDecodePlan.sides(width: 3000, height: 2000, quickSide: ImageDecodePlan.viewerQuickSide) == [3000])
        #expect(ImageDecodePlan.sides(width: 6000, height: 4000, quickSide: ImageDecodePlan.viewerQuickSide) == [2048, 4096])
        #expect(ImageDecodePlan.sides(width: 3000, height: 2000) == [1280, 3000])
    }

    // MARK: what it remembers, and the setting

    @Test("memory and the setting have defaults and survive a damaged file")
    func memory() throws {
        #expect(AppPreferences().opensPicturesInViewer)
        let decoded = try JSONDecoder().decode(AppPreferences.self, from: Data(#"{"opensPicturesInViewer":"yes"}"#.utf8))
        #expect(decoded.opensPicturesInViewer)
        var off = AppPreferences()
        off.opensPicturesInViewer = false
        let back = try JSONDecoder().decode(AppPreferences.self, from: JSONEncoder().encode(off))
        #expect(!back.opensPicturesInViewer)
        let blank = try JSONDecoder().decode(ImageViewerMemory.self, from: Data("{}".utf8))
        #expect(blank.showsFilmstrip && blank.frame == nil)
        var mem = ImageViewerMemory()
        mem.showsFilmstrip = false
        mem.frame = SessionFrame(x: 10, y: 20, width: 800, height: 600)
        #expect(try JSONDecoder().decode(ImageViewerMemory.self, from: JSONEncoder().encode(mem)) == mem)
    }
}
