import Testing

@testable import SuperExplorerCore

@Suite("Context menu layout")
struct ContextMenuLayoutTests {
    typealias Item = ContextMenuLayout.Item

    private func ids(_ slots: [ContextMenuLayout.Slot]) -> [String] {
        slots.map { slot in
            switch slot {
            case .item(let id): return id
            case .separator: return "-"
            }
        }
    }

    @Test func groupsAreSeparatedByADividerAndOrderedWithinTheGroup() {
        let slots = ContextMenuLayout.arrange([
            Item(id: "rename", group: 20, order: 2),
            Item(id: "copy", group: 30, order: 1),
            Item(id: "open", group: 1, order: 1),
            Item(id: "info", group: 20, order: 1),
            Item(id: "trash", group: 6, order: 1),
            Item(id: "open-with", group: 1, order: 2),
        ])
        #expect(ids(slots) == ["open", "open-with", "-", "trash", "-", "info", "rename", "-", "copy"])
    }

    @Test func noDividerAtTheEndsAndNoDoubleDivider() {
        #expect(ids(ContextMenuLayout.arrange([])) == [])
        #expect(ids(ContextMenuLayout.arrange([Item(id: "only", group: 30, order: 1)])) == ["only"])
        // a group whose items were all filtered out simply is not in the list: its neighbours get ONE divider
        let slots = ContextMenuLayout.arrange([Item(id: "a", group: 1, order: 1), Item(id: "b", group: 90, order: 1)])
        #expect(ids(slots) == ["a", "-", "b"])
    }

    @Test func tiesKeepRegistrationOrder() {
        let slots = ContextMenuLayout.arrange([
            Item(id: "first", group: 20, order: 5), Item(id: "second", group: 20, order: 5), Item(id: "third", group: 20, order: 5),
        ])
        #expect(ids(slots) == ["first", "second", "third"])
    }

    @Test func anAlternateSitsRightBehindItsPrimaryWhateverItsOwnPlace() {
        let slots = ContextMenuLayout.arrange([
            Item(id: "copy-path", group: 99, order: 99, alternateOf: "copy"),
            Item(id: "copy", group: 30, order: 1),
            Item(id: "share", group: 30, order: 9),
        ])
        #expect(ids(slots) == ["copy", "copy-path", "share"])
    }

    @Test func anAlternateWithoutItsPrimaryIsDropped() {
        let slots = ContextMenuLayout.arrange([
            Item(id: "copy-path", group: 30, order: 2, alternateOf: "copy"), Item(id: "paste", group: 30, order: 3),
        ])
        #expect(ids(slots) == ["paste"])
    }

    @Test func finderBlocksAreInFinderOrder() {
        let blocks = [
            ContextMenuGroup.open, ContextMenuGroup.trash, ContextMenuGroup.new, ContextMenuGroup.file, ContextMenuGroup.clipboard,
            ContextMenuGroup.extras, ContextMenuGroup.view, ContextMenuGroup.tags, ContextMenuGroup.services,
        ]
        #expect(blocks == blocks.sorted())
        #expect(Set(blocks).count == blocks.count)
        // Finder keeps Move to Trash in the top block, right under Open — not last
        #expect(ContextMenuGroup.trash < ContextMenuGroup.file)
    }
}
