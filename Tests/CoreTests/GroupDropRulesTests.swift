import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("D2 · Dragging and groups — make a group, drop on a tile")
struct GroupDropRulesTests {
    // MARK: split

    @Test("Folders and the rest, in drag order; a package is a file")
    func splitFoldersAndOthers() throws {
        let box = try Sandbox()
        let a = try box.folder("A")
        let file = try box.file("f.txt")
        let b = try box.folder("B")
        let app = try box.folder("Tool.app")
        let split = GroupDropRules.split(DropSourceFacts(urls: [a, file, b, app]))
        #expect(split.folders == [a, b])
        #expect(split.others == [file, app])
    }

    // MARK: ⌥⌘ onto a folder — make a group

    @Test("Folders dropped on a folder make a group of the target and the dropped ones, the target first")
    func makeFromFolders() throws {
        let box = try Sandbox()
        let target = try box.folder("Projects")
        let clients = try box.folder("Clients")
        let media = try box.folder("Media")
        let decision = GroupDropRules.make(facts: DropSourceFacts(urls: [clients, media]), onto: target)
        #expect(decision == .make(target: target, dropped: [clients, media]))
        #expect(decision.isMake)
    }

    @Test("Only folders can be grouped: a file or a package among the dragged items refuses the whole drop")
    func makeNeedsFolders() throws {
        let box = try Sandbox()
        let target = try box.folder("Projects")
        let folder = try box.folder("Clients")
        let file = try box.file("notes.txt")
        let package = try box.folder("Tool.app")
        #expect(GroupDropRules.make(facts: DropSourceFacts(urls: [folder, file]), onto: target) == .refuse(.notAllFolders))
        #expect(GroupDropRules.make(facts: DropSourceFacts(urls: [package]), onto: target) == .refuse(.notAllFolders))
        #expect(GroupDropRules.make(facts: DropSourceFacts(urls: []), onto: target) == .refuse(.nothingDragged))
    }

    @Test("The target must be a folder; dragged along with others it is just the first folder; alone it is no group")
    func makeTargetRules() throws {
        let box = try Sandbox()
        let target = try box.folder("Projects")
        let other = try box.folder("Clients")
        let file = try box.file("notes.txt")
        let package = try box.folder("Tool.app")
        #expect(GroupDropRules.make(facts: DropSourceFacts(urls: [other]), onto: file) == .refuse(.targetNotAFolder))
        #expect(GroupDropRules.make(facts: DropSourceFacts(urls: [other]), onto: package) == .refuse(.targetNotAFolder))
        #expect(GroupDropRules.make(facts: DropSourceFacts(urls: [other]), onto: box.url("gone")) == .refuse(.targetNotAFolder))
        // a selection that holds the target: the target is not "dropped on itself", the others join it
        #expect(GroupDropRules.make(facts: DropSourceFacts(urls: [target, other]), onto: target) == .make(target: target, dropped: [other]))
        // nothing but the target
        #expect(GroupDropRules.make(facts: DropSourceFacts(urls: [target]), onto: target) == .refuse(.nothingToAdd))
    }

    @Test("By identity, not by spelling: the same folder through a link or another spelling is the target")
    func makeByIdentity() throws {
        let box = try Sandbox()
        let target = try box.folder("Projects")
        let other = try box.folder("Clients")
        let link = box.url("link-to-projects")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        // the target reached through a link, dragged with another folder: the link IS the target (stat follows it)
        let viaLink = DropSourceFacts(urls: [target, other])
        #expect(GroupDropRules.make(facts: viaLink, onto: link) == .make(target: link, dropped: [other]))
        // an upper-case spelling of the same path (the volume is case-insensitive here only if the test disk is: skip when it is not)
        let shouted = URL(fileURLWithPath: target.path.replacingOccurrences(of: "Projects", with: "PROJECTS"))
        if FileManager.default.fileExists(atPath: shouted.path) {
            #expect(GroupDropRules.make(facts: DropSourceFacts(urls: [target]), onto: shouted) == .refuse(.nothingToAdd))
        }
    }

    @Test("A folder that holds the target cannot be grouped with it (the whole drop is refused)")
    func makeRefusesAncestors() throws {
        let box = try Sandbox()
        let outer = try box.folder("Outer")
        let target = try box.folder("Outer/Inner/Target")
        let sibling = try box.folder("Sibling")
        #expect(GroupDropRules.make(facts: DropSourceFacts(urls: [outer]), onto: target) == .refuse(.holdsTarget))
        #expect(GroupDropRules.make(facts: DropSourceFacts(urls: [sibling, outer]), onto: target) == .refuse(.holdsTarget))
        // a link to the ancestor is the ancestor
        let link = box.url("link-to-outer")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outer)
        #expect(GroupDropRules.make(facts: DropSourceFacts(urls: [outer]), onto: link.appendingPathComponent("Inner/Target")) == .refuse(.holdsTarget))
        // a folder INSIDE the target is fine: it is only a reference
        let inside = try box.folder("Outer/Inner/Target/Deep")
        #expect(GroupDropRules.make(facts: DropSourceFacts(urls: [inside]), onto: target) == .make(target: target, dropped: [inside]))
    }

    // MARK: onto a group's tile

    private func group(_ folders: [URL], parent: URL) -> FolderGroup {
        FolderGroup(id: "g", name: "Group", color: .blue, parent: parent.path, folders: folders.map { GroupFolder(path: $0.path) })
    }

    private func tile(_ urls: [URL], _ group: FolderGroup, offered: DragOperations = .everything, own: Bool = true) -> GroupDropRules.TileDecision {
        GroupDropRules.tile(facts: GroupDropRules.TileFacts(DropSourceFacts(urls: urls)), group: group, offered: offered, isOwnDrag: own)
    }

    @Test("Folders join the group; a folder it holds already does not join twice")
    func tileAddsFolders() throws {
        let box = try Sandbox()
        let held = try box.folder("Held")
        let fresh = try box.folder("Fresh")
        let g = group([held], parent: box.root)
        guard case .accept(let plan) = tile([fresh, held], g) else { Issue.record("a new folder is accepted"); return }
        #expect(plan.add == [fresh])
        #expect(plan.move == nil, "no file to move")
        #expect(plan.count == 1)
        #expect(tile([held], g) == .refuse(.nothingToDo), "the group holds it: nothing to do, no highlight")
    }

    @Test("Files (and packages) move into the group's FIRST folder with D1's rules; ⌥ copies; another app's items and other disks copy")
    func tileMovesFilesIntoTheFirstFolder() throws {
        let box = try Sandbox()
        let first = try box.folder("First")
        let second = try box.folder("Second")
        let file = try box.file("Loose/a.txt")
        let package = try box.folder("Loose/Tool.app")
        let g = group([first, second], parent: box.root)

        guard case .accept(let move) = tile([file, package], g), case .accept(let items, let choice)? = move.move else { Issue.record("files move"); return }
        #expect(items == [file, package] && choice == DropChoice(mode: .move))
        #expect(move.add.isEmpty)

        guard case .accept(let copy) = tile([file], g, offered: .copy), case .accept(_, let copyChoice)? = copy.move else { Issue.record("⌥ copies"); return }
        #expect(copyChoice == DropChoice(mode: .copy, reason: .option))

        guard case .accept(let foreign) = tile([file], g, own: false), case .accept(_, let foreignChoice)? = foreign.move else { Issue.record("Finder's items copy"); return }
        #expect(foreignChoice == DropChoice(mode: .copy, reason: .foreign))
    }

    @Test("Folders and files together: the folders join, the files move — and a dragged folder may be the group's first folder")
    func tileMixed() throws {
        let box = try Sandbox()
        let first = try box.folder("First")
        let fresh = try box.folder("Fresh")
        let file = try box.file("Loose/a.txt")
        let g = group([first], parent: box.root)
        guard case .accept(let plan) = tile([fresh, first, file], g), case .accept(let items, _)? = plan.move else { Issue.record("both parts"); return }
        #expect(plan.add == [fresh], "First is held already")
        #expect(items == [file], "the file goes into First although First was dragged too: a folder is a reference here, nothing goes into itself")
        #expect(plan.count == 2)
    }

    @Test("Where the files already are, or where the first folder is gone, only the folders count; with none the drop is refused")
    func tileRefusals() throws {
        let box = try Sandbox()
        let first = try box.folder("First")
        let inside = try box.file("First/a.txt")
        let outside = try box.file("Loose/b.txt")
        let fresh = try box.folder("Fresh")
        let g = group([first], parent: box.root)
        // the file is in the first folder already
        #expect(tile([inside], g) == .refuse(.cannotMove(.alreadyThere)))
        // … but a new folder still joins
        guard case .accept(let plan) = tile([inside, fresh], g) else { Issue.record("the folder joins"); return }
        #expect(plan.add == [fresh] && plan.move == nil)
        // a group whose first folder is gone cannot take files
        let gone = group([box.url("Gone"), first], parent: box.root)
        #expect(tile([outside], gone) == .refuse(.cannotMove(.notAFolder)))
        // a group that holds no folder has nowhere to move files
        let empty = group([], parent: box.root)
        #expect(tile([outside], empty) == .refuse(.nothingToDo))
        #expect(tile([], g) == .refuse(.nothingDragged))
    }

    @Test("A drag that offers only an alias (⌃) does nothing on a tile, as everywhere")
    func tileLinkOnlyIsRefused() throws {
        let box = try Sandbox()
        let first = try box.folder("First")
        let fresh = try box.folder("Fresh")
        let g = group([first], parent: box.root)
        #expect(tile([fresh], g, offered: .link) == .refuse(.unsupportedOperation))
        #expect(tile([fresh], g, offered: []) == .refuse(.unsupportedOperation))
        // ⌘ (generic) and ⌥ (copy) are fine for folders: they are references
        #expect(tile([fresh], g, offered: .generic).isAccepted && tile([fresh], g, offered: .copy).isAccepted)
    }
}
