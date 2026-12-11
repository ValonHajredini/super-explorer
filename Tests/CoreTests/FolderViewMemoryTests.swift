import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("The view choice is remembered per folder")
struct FolderViewMemoryTests {
    @Test func aFolderRemembersItsOwnView() {
        var memory = FolderViewMemory()
        let photos = URL(fileURLWithPath: "/Users/x/Photos")
        let docs = URL(fileURLWithPath: "/Users/x/Documents")
        #expect(memory.mode(for: photos) == nil, "a folder nobody chose a view for has none")
        memory.remember("icon", for: photos)
        memory.remember("list", for: docs)
        #expect(memory.mode(for: photos) == "icon" && memory.mode(for: docs) == "list")
        memory.remember("column", for: photos)
        #expect(memory.mode(for: photos) == "column", "the latest choice wins")
        memory.forget(photos)
        #expect(memory.mode(for: photos) == nil && memory.count == 1)
    }

    @Test func theSameFolderInAnotherSpellingIsTheSameFolder() {
        var memory = FolderViewMemory()
        memory.remember("icon", for: URL(fileURLWithPath: "/Users/x/Photos/"))
        #expect(memory.mode(for: URL(fileURLWithPath: "/Users/x/./Photos")) == "icon")
        #expect(memory.mode(for: URL(fileURLWithPath: "/Users/x/Photos/../Photos")) == "icon")
    }

    @Test func theOldestChoicesGoFirstWhenItGrows() {
        var memory = FolderViewMemory()
        for i in 0..<(FolderViewMemory.capacity + 25) { memory.remember("icon", for: URL(fileURLWithPath: "/f/\(i)")) }
        #expect(memory.count == FolderViewMemory.capacity)
        #expect(memory.mode(for: URL(fileURLWithPath: "/f/0")) == nil)
        #expect(memory.mode(for: URL(fileURLWithPath: "/f/\(FolderViewMemory.capacity + 24)")) == "icon")
        // choosing an old folder's view again makes it the newest, so it survives the next purge
        memory.remember("list", for: URL(fileURLWithPath: "/f/30"))
        for i in 0..<30 { memory.remember("icon", for: URL(fileURLWithPath: "/g/\(i)")) }
        #expect(memory.mode(for: URL(fileURLWithPath: "/f/30")) == "list")
    }

    @Test func survivesAJSONRoundTrip() throws {
        var memory = FolderViewMemory()
        memory.remember("icon", for: URL(fileURLWithPath: "/a"))
        memory.remember("list", for: URL(fileURLWithPath: "/b"))
        let back = try JSONDecoder().decode(FolderViewMemory.self, from: JSONEncoder().encode(memory))
        #expect(back == memory)
        #expect(back.mode(for: URL(fileURLWithPath: "/b")) == "list")
    }
}
