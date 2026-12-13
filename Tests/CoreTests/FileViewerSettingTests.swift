import Foundation
import Testing

@testable import SuperExplorerCore

/// X7 — who holds the system's "Show in Finder" (`NSFileViewer`) and what ticking / unticking the checkbox writes.
@Suite("File viewer setting (X7)")
struct FileViewerSettingTests {
    static let us = "app.superexplorer.SuperExplorer"
    func setting(_ current: String?) -> FileViewerSetting { FileViewerSetting(ownID: Self.us, current: current) }

    @Test func noValueIsFinder() {
        #expect(setting(nil).owner == .finder)
        #expect(setting(nil).isOn == false)
        #expect(setting(nil).otherID == nil)
    }

    @Test func anEmptyOrBlankValueIsFinderToo() {
        #expect(setting("").owner == .finder)
        #expect(setting("   ").owner == .finder)
    }

    @Test func finderSpeltOutIsFinderNotAnotherApp() {
        #expect(setting("com.apple.finder").owner == .finder)
        #expect(setting("com.apple.Finder").owner == .finder)
        #expect(setting("com.apple.finder").otherID == nil)
    }

    @Test func ourOwnIdentifierIsUs() {
        #expect(setting(Self.us).owner == .us)
        #expect(setting(Self.us).isOn)
        #expect(setting(" \(Self.us) ").isOn, "stray spaces do not make it somebody else")
    }

    @Test func identifiersAreCaseInsensitive() {
        #expect(setting(Self.us.uppercased()).owner == .us)
        #expect(setting(Self.us.lowercased()).owner == .us)
    }

    @Test func anotherAppIsNamedByItsIdentifier() {
        let forklift = setting("com.binarynights.ForkLift")
        #expect(forklift.owner == .other("com.binarynights.ForkLift"))
        #expect(forklift.otherID == "com.binarynights.ForkLift")
        #expect(forklift.isOn == false)
    }

    @Test func tickingTakesItWhoeverHadIt() {
        #expect(setting(nil).writeOnTick == .set(Self.us))
        #expect(setting("com.binarynights.ForkLift").writeOnTick == .set(Self.us))
        #expect(setting("com.apple.finder").writeOnTick == .set(Self.us))
        #expect(setting(Self.us).writeOnTick == .leave, "already ours: nothing to write")
    }

    @Test func untickingRemovesTheKeyOnlyWhileItIsOurs() {
        #expect(setting(Self.us).writeOnUntick == .remove)
        #expect(setting(Self.us.uppercased()).writeOnUntick == .remove)
        #expect(setting("com.binarynights.ForkLift").writeOnUntick == .leave, "another app's value is never removed")
        #expect(setting("com.apple.finder").writeOnUntick == .leave)
        #expect(setting(nil).writeOnUntick == .leave)
    }

    @Test func theValueAfterAWrite() {
        let held = setting("com.binarynights.ForkLift")
        #expect(held.value(after: .leave) == "com.binarynights.ForkLift")
        #expect(held.value(after: .remove) == nil)
        #expect(held.value(after: .set(Self.us)) == Self.us)
    }
}
