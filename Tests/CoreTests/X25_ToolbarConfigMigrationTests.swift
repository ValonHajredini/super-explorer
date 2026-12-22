import Testing

@testable import SuperExplorerCore

@Suite("X25 · A customised toolbar keeps its view and layout control")
struct X25_ToolbarConfigMigrationTests {
    @Test func bothOldItemsBecomeOneAtTheFirstPlace() {
        let saved = ["toggleSidebar", "nav", "address", "NSToolbarFlexibleSpaceItem", "view-switch", "split-switch", "search"]
        #expect(ToolbarConfigMigration.viewAndLayout(saved) == ["toggleSidebar", "nav", "address", "NSToolbarFlexibleSpaceItem", "view-layout", "search"])
    }

    @Test func theUsersOrderIsKept() {
        // layout first, a button of their own between the two
        let saved = ["split-switch", "search", "view-switch", "preview.toggle"]
        #expect(ToolbarConfigMigration.viewAndLayout(saved) == ["view-layout", "search", "preview.toggle"])
    }

    @Test func oneOldItemIsEnough() {
        #expect(ToolbarConfigMigration.viewAndLayout(["nav", "view-switch", "search"]) == ["nav", "view-layout", "search"])
        #expect(ToolbarConfigMigration.viewAndLayout(["nav", "split-switch"]) == ["nav", "view-layout"])
    }

    @Test func aListWithNeitherIsLeftAlone() {
        // the user took both off on purpose: they do not come back
        #expect(ToolbarConfigMigration.viewAndLayout(["nav", "search"]) == nil)
        #expect(ToolbarConfigMigration.viewAndLayout([]) == nil)
        // already migrated: nothing more to do
        #expect(ToolbarConfigMigration.viewAndLayout(["nav", "view-layout"]) == nil)
    }

    @Test func theNewItemNeverAppearsTwice() {
        #expect(ToolbarConfigMigration.viewAndLayout(["view-layout", "view-switch", "nav"]) == ["view-layout", "nav"])
        #expect(ToolbarConfigMigration.viewAndLayout(["view-switch", "view-layout"]) == ["view-layout"])
    }

    @Test func theSavedConfigurationIsRewrittenAndTheRestKept() throws {
        let saved: [String: Any] = [
            "TB Display Mode": 2, "TB Is Shown": 1,
            "TB Item Identifiers": ["nav", "view-switch", "split-switch"],
            "TB Default Item Identifiers": ["nav", "view-switch", "split-switch", "search"],
        ]
        let migrated = try #require(ToolbarConfigMigration.migrate(configuration: saved))
        #expect(migrated["TB Item Identifiers"] as? [String] == ["nav", "view-layout"])
        #expect(migrated["TB Default Item Identifiers"] as? [String] == ["nav", "view-layout", "search"])
        #expect(migrated["TB Display Mode"] as? Int == 2)
        #expect(migrated["TB Is Shown"] as? Int == 1)
    }

    @Test("TB5: the system's sidebar button becomes the app's own, where it was; one that was taken off stays off")
    func theSidebarButton() {
        let saved: [String: Any] = ["TB Item Identifiers": ["NSToolbarToggleSidebarItem", "nav", "path-bar", "view-switch"]]
        #expect(ToolbarConfigMigration.migrate(configuration: saved)?["TB Item Identifiers"] as? [String] == ["sidebar.toggle", "nav", "path-bar", "view-layout"])
        #expect(ToolbarConfigMigration.migrate(configuration: ["TB Item Identifiers": ["sidebar.toggle", "nav"]]) == nil)
        #expect(ToolbarConfigMigration.sidebarButton(["nav", "path-bar"]) == nil)
    }

    @Test func aConfigurationWithoutListsIsUnchanged() {
        // a toolbar nobody customised only saves its display mode and size
        #expect(ToolbarConfigMigration.migrate(configuration: ["TB Display Mode": 2, "TB Size Mode": 1]) == nil)
    }
}
