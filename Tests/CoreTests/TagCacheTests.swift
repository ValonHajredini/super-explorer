import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("T1 · The tags of the files the views have asked about (X28)")
struct TagCacheTests {
    private let red = [FinderTag(name: "Red", color: .red)]

    private func files(_ range: Range<Int>, in folder: String, tags: [FinderTag] = []) -> [(path: String, tags: [FinderTag])] {
        range.map { ("\(folder)/file-\($0).txt", tags) }
    }

    @Test func aFileIsFoundByItsPathAndByItsFolder() {
        var cache = TagCache()
        #expect(cache.store([("/w/a.txt", red), ("/w/b.txt", []), ("/c.txt", [])]).sorted() == ["/", "/w"], "each folder once")
        #expect(cache["/w/a.txt"] == red && cache["/w/b.txt"] == [] && cache["/w/c.txt"] == nil, "no tags is an answer, not known is none")
        #expect(cache.files(in: "/w") == ["/w/a.txt", "/w/b.txt"] && cache.files(in: "/") == ["/c.txt"] && cache.files(in: "/x").isEmpty)
        // read again: the new tags count, and the file is in its folder once
        cache.store([("/w/b.txt", red)])
        #expect(cache["/w/b.txt"] == red && cache.files(in: "/w").count == 2 && cache.count == 3)
        // a name is the same name composed and decomposed
        cache.store([("/w/Caf\u{E9}", red)])
        #expect(cache["/w/Cafe\u{301}"] == red)
        cache.forget(folder: "/w")
        #expect(cache.count == 1 && cache["/w/a.txt"] == nil && cache.folders == ["/"])
    }

    @Test func aFolderLetsGoOfTheFilesReadLongestAgo() {
        var cache = TagCache(filesPerFolder: 100, files: 1_000)
        cache.store(files(0..<100, in: "/big"))
        #expect(cache.count == 100)
        cache.store(files(100..<101, in: "/big"))
        #expect(cache.count == 50, "room for many, not for one")
        #expect(cache["/big/file-100.txt"] != nil && cache["/big/file-51.txt"] != nil && cache["/big/file-50.txt"] == nil)
        // more at once than a folder may have: the last ones stay
        cache.store(files(0..<1_000, in: "/other"))
        #expect(cache.files(in: "/other").count <= 100 && cache["/other/file-999.txt"] != nil)
        #expect(cache.count == cache.folders.reduce(0) { $0 + cache.files(in: $1).count })
    }

    @Test func theFoldersNobodyShowsGoFirst() {
        var cache = TagCache(filesPerFolder: 100, files: 200)
        cache.store(files(0..<100, in: "/shown"))
        cache.store(files(0..<90, in: "/gone"))
        cache.store(files(0..<20, in: "/new"), followed: ["/shown"])
        #expect(cache.files(in: "/shown").count == 100 && cache.files(in: "/gone").isEmpty && cache.files(in: "/new").count == 20)
        // nothing but shown folders: the one with the most files lets go of some
        cache.store(files(0..<90, in: "/more"), followed: ["/shown", "/new"])
        #expect(cache.count <= 200 && cache.files(in: "/shown").count == 50 && cache.files(in: "/new").count == 20 && cache.files(in: "/more").count == 90)
        for i in 0..<50 { cache.store(files(0..<30, in: "/f\(i)"), followed: (0...i).map { "/f\($0)" }) }
        #expect(cache.count <= 200 && cache["/f49/file-29.txt"] != nil)
    }

    /// Scrolling through a big folder reads some fifty files a step. From the 20,000th on every one of them had the whole cache gone through:
    /// more than two seconds of the processor for every step.
    @Test func aStepThroughABigFolderAlwaysCostsTheSame() {
        var cache = TagCache()
        let clock = ContinuousClock()
        let took = clock.measure {
            for step in 0..<4_000 { cache.store(files(step * 50..<(step + 1) * 50, in: "/Users/demo/Projects/app/pictures"), followed: ["/Users/demo/Projects/app/pictures"]) }
        }
        #expect(cache.count <= cache.filesPerFolder && cache["/Users/demo/Projects/app/pictures/file-199999.txt"] != nil)
        #expect(took < .seconds(10), "200,000 files: \(took)")
    }
}
