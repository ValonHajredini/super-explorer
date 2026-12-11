import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("D1 · Drop rules — move, copy or refuse")
struct DropRulesTests {
    // MARK: move or copy

    @Test("Move by default; ⌥ copies; ⌘ moves even to another disk; another app's items and another disk copy")
    func chooseMode() {
        let all = DragOperations.everything
        // an own drag on one volume: a plain move
        #expect(DropRules.choose(offered: all, isOwnDrag: true, crossesVolumes: false) == DropChoice(mode: .move))
        // ⌥ narrows the mask to `copy`
        #expect(DropRules.choose(offered: .copy, isOwnDrag: true, crossesVolumes: false) == DropChoice(mode: .copy, reason: .option))
        // ⌘ narrows it to `generic` (or `move`): a move, also across volumes and for other apps' items
        #expect(DropRules.choose(offered: .generic, isOwnDrag: true, crossesVolumes: true) == DropChoice(mode: .move, reason: .command))
        #expect(DropRules.choose(offered: .move, isOwnDrag: false, crossesVolumes: true) == DropChoice(mode: .move, reason: .command))
        // Finder's items copy; so does anything that leaves the volume
        #expect(DropRules.choose(offered: all, isOwnDrag: false, crossesVolumes: false) == DropChoice(mode: .copy, reason: .foreign))
        #expect(DropRules.choose(offered: all, isOwnDrag: true, crossesVolumes: true) == DropChoice(mode: .copy, reason: .otherVolume))
        // ⌥ wins over the volume rule's reason
        #expect(DropRules.choose(offered: .copy, isOwnDrag: false, crossesVolumes: true) == DropChoice(mode: .copy, reason: .option))
    }

    @Test("A drag that only offers an alias (⌃) is refused; so is one that offers nothing")
    func linkOnlyIsRefused() {
        #expect(DropRules.choose(offered: .link, isOwnDrag: true, crossesVolumes: false) == nil)
        #expect(DropRules.choose(offered: [], isOwnDrag: true, crossesVolumes: false) == nil)
        #expect(DropRules.choose(offered: .delete, isOwnDrag: true, crossesVolumes: false) == nil)
    }

    @Test("DragOperations has NSDragOperation's raw values (the app converts the mask by raw value)")
    func rawValues() {
        #expect(DragOperations.copy.rawValue == 1)
        #expect(DragOperations.link.rawValue == 2)
        #expect(DragOperations.generic.rawValue == 4)
        #expect(DragOperations.move.rawValue == 16)
        #expect(DragOperations.delete.rawValue == 32)
    }

    // MARK: what a drop acts on — by file identity

    @Test("A drop onto the folder the items are in does nothing; items from elsewhere go; the ones already there are skipped")
    func alreadyThere() throws {
        let box = try Sandbox()
        let a = try box.file("Alpha/a.txt")
        let b = try box.file("Beta/b.txt")
        let alpha = try box.folder("Alpha")
        let beta = try box.folder("Beta")

        let both = DropSourceFacts(urls: [a, b])
        let intoAlpha = both.resolve(into: alpha)
        #expect(intoAlpha.items == [b], "a.txt is in Alpha already: only b.txt moves")
        #expect(intoAlpha.isAccepted)
        #expect(DropSourceFacts(urls: [a]).resolve(into: alpha).refusal == .alreadyThere)
        #expect(DropSourceFacts(urls: [a]).resolve(into: alpha).items.isEmpty)
        #expect(DropSourceFacts(urls: [a]).resolve(into: beta).items == [a])
    }

    @Test("Already-there is decided by inode, however the folder is spelled — a link to it, another Unicode form, /private/var")
    func alreadyThereByIdentity() throws {
        let box = try Sandbox()
        let file = try box.file("Café/a.txt")
        let folder = try box.folder("Café")
        // a symlink to the folder is the same folder
        let link = box.url("link-to-cafe")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        #expect(DropSourceFacts(urls: [file]).resolve(into: link).refusal == .alreadyThere)
        // the same name in the other Unicode form, as a pasteboard may spell it (APFS treats the two as one name)
        let nfd = URL(string: "file://" + box.root.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)! + "/Cafe%CC%81")!
        #expect(nfd.path.unicodeScalars.contains("\u{301}"), "the URL really carries the decomposed form")
        #expect(DropSourceFacts(urls: [file]).resolve(into: nfd).refusal == .alreadyThere)
        // `/var/…` for `/private/var/…` (the sandbox root is the real path; the other spelling is the same place)
        if box.root.path.hasPrefix("/private/var/") {
            let short = URL(fileURLWithPath: String(box.root.path.dropFirst("/private".count))).appendingPathComponent("Café")
            #expect(DropSourceFacts(urls: [file]).resolve(into: short).refusal == .alreadyThere)
            // the item itself named through the short path is the same item
            let shortFile = URL(fileURLWithPath: String(file.path.dropFirst("/private".count)))
            #expect(DropSourceFacts(urls: [shortFile]).resolve(into: folder).refusal == .alreadyThere)
        }
    }

    @Test("A folder cannot go into itself, into its own subfolder, or through a link to either")
    func intoItself() throws {
        let box = try Sandbox()
        let alpha = try box.folder("Alpha")
        let inner = try box.folder("Alpha/inner/deeper")
        let other = try box.folder("Other")
        let facts = DropSourceFacts(urls: [alpha])
        #expect(facts.resolve(into: alpha).refusal == .intoItself)
        #expect(facts.resolve(into: inner).refusal == .intoItself)
        #expect(facts.resolve(into: other).items == [alpha])
        let link = box.url("link-to-deeper")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: inner)
        #expect(facts.resolve(into: link).refusal == .intoItself, "a link to a folder inside it is that folder")
        // one dragged folder that cannot go there refuses the whole drop (Finder shows no target either)
        let file = try box.file("Other/x.txt")
        #expect(DropSourceFacts(urls: [alpha, file]).resolve(into: inner).refusal == .intoItself)
        // a selection dragged over one of its own folders is no target
        #expect(DropSourceFacts(urls: [alpha, other]).resolve(into: other).refusal == .intoItself)
    }

    @Test("A file or a missing folder is no target")
    func notAFolder() throws {
        let box = try Sandbox()
        let file = try box.file("a.txt")
        let target = try box.file("b.txt")
        #expect(DropSourceFacts(urls: [file]).resolve(into: target).refusal == .notAFolder)
        #expect(DropSourceFacts(urls: [file]).resolve(into: box.url("gone")).refusal == .notAFolder)
        #expect(DropSourceFacts(urls: []).resolve(into: box.root).refusal == .nothingDragged)
        #expect(DropSourceFacts(urls: [URL(string: "https://example.com/x")!]).resolve(into: box.root).refusal == .nothingDragged)
    }

    @Test("Repeats collapse and an item inside another dragged folder is not a second thing to move")
    func repeatsAndNesting() throws {
        let box = try Sandbox()
        let folder = try box.folder("Alpha")
        let child = try box.file("Alpha/child.txt")
        let grandchild = try box.file("Alpha/sub/deep.txt")
        let loose = try box.file("loose.txt")
        let target = try box.folder("Target")
        let facts = DropSourceFacts(urls: [folder, child, loose, folder, grandchild])
        #expect(facts.resolve(into: target).items == [folder, loose])
        // a name that only SHARES a prefix is not inside it
        let sibling = try box.file("Alpha 2/x.txt")
        #expect(DropSourceFacts(urls: [folder, sibling]).resolve(into: target).items == [folder, sibling])
    }

    @Test("Items on another volume than the folder are noticed (st_dev), so the drop copies")
    func crossesVolumes() throws {
        let box = try Sandbox()
        let file = try box.file("a.txt")
        // /dev is its own file system (devfs)
        let resolution = DropSourceFacts(urls: [file]).resolve(into: URL(fileURLWithPath: "/dev"))
        #expect(resolution.items == [file])
        #expect(resolution.crossesVolumes)
        #expect(!DropSourceFacts(urls: [file]).resolve(into: try box.folder("Here")).crossesVolumes)
    }

    // MARK: the whole decision

    @Test("decide: move into a folder, copy with ⌥ or from Finder, refuse where the items are already")
    func decide() throws {
        let box = try Sandbox()
        let file = try box.file("Alpha/a.txt")
        let alpha = try box.folder("Alpha")
        let beta = try box.folder("Beta")
        let facts = DropSourceFacts(urls: [file])
        #expect(DropDecision.decide(facts: facts, into: beta, offered: .everything, isOwnDrag: true) == .accept(items: [file], choice: DropChoice(mode: .move)))
        #expect(DropDecision.decide(facts: facts, into: beta, offered: .copy, isOwnDrag: true) == .accept(items: [file], choice: DropChoice(mode: .copy, reason: .option)))
        #expect(DropDecision.decide(facts: facts, into: beta, offered: .everything, isOwnDrag: false) == .accept(items: [file], choice: DropChoice(mode: .copy, reason: .foreign)))
        #expect(DropDecision.decide(facts: facts, into: alpha, offered: .everything, isOwnDrag: true) == .refuse(.alreadyThere))
        #expect(DropDecision.decide(facts: facts, into: beta, offered: .link, isOwnDrag: true) == .refuse(.unsupportedOperation))
        #expect(!DropDecision.refuse(.alreadyThere).isAccepted)
    }
}
