import Testing

@testable import SuperExplorerCore

@Suite("X16 · Folder colour = the last colour tag")
struct FolderColorTests {
    // MARK: the rule, as measured with Quick Look's icon on macOS 27.2

    @Test("the last tag that has a colour wins")
    func lastColourWins() {
        #expect(FolderColor.color(ofRaws: ["Red\n6", "Blue\n4"]) == .blue)
        #expect(FolderColor.color(ofRaws: ["Blue\n4", "Red\n6"]) == .red)
        #expect(FolderColor.color(ofRaws: ["Purple\n3"]) == .purple)
    }

    @Test("a tag with a name of its own counts through its digit")
    func customNameCounts() {
        #expect(FolderColor.color(ofRaws: ["Urgent\n6"]) == .red)
        #expect(FolderColor.color(ofRaws: ["Green\n2", "Urgent\n6"]) == .red)
    }

    @Test("a tag without a colour is skipped, and no colour at all is none")
    func noColour() {
        #expect(FolderColor.color(ofRaws: ["Work\n0"]) == .none)
        #expect(FolderColor.color(ofRaws: []) == .none)
        #expect(FolderColor.color(ofRaws: ["Work\n0", "Green\n2"]) == .green)
        #expect(FolderColor.color(ofRaws: ["Green\n2", "Work\n0"]) == .green)
    }

    @Test("a string with no digit means the colour of its standard name")
    func bareNames() {
        #expect(FolderColor.color(ofRaws: ["Red"]) == .red)
        #expect(FolderColor.color(ofRaws: ["Clients"]) == .none)
        // the user's language: a German Mac's "Rot" is red
        let german = StandardTags(names: ["", "Grau", "Grün", "Violett", "Blau", "Gelb", "Rot", "Orange"])
        #expect(FolderColor.color(ofRaws: ["Rot"], standard: german) == .red)
        #expect(FolderColor.color(ofRaws: ["Rot\n6"], standard: german) == .red)
    }

    // MARK: choosing a colour

    @Test("the chosen colour's standard tag goes last, the other standard colours go, named tags stay in order")
    func choosing() {
        let raws = ["Clients\n0", "Red\n6", "Work\n0", "Blue\n4"]
        #expect(FolderColor.setting(.green, in: raws) == ["Clients\n0", "Work\n0", "Green\n2"])
        #expect(FolderColor.color(ofRaws: FolderColor.setting(.green, in: raws)) == .green)
    }

    @Test("a named coloured tag stays and loses to the chosen colour")
    func namedColouredTagLoses() {
        let raws = ["Urgent\n6"]
        let after = FolderColor.setting(.blue, in: raws)
        #expect(after == ["Urgent\n6", "Blue\n4"])
        #expect(FolderColor.color(ofRaws: after) == .blue)
    }

    @Test("No Color takes the standard colour tags off and nothing else")
    func noColor() {
        let raws = ["Clients\n0", "Red\n6", "Urgent\n6", "Blue\n4"]
        #expect(FolderColor.setting(nil, in: raws) == ["Clients\n0", "Urgent\n6"])
        #expect(FolderColor.setting(TagColor.none, in: raws) == ["Clients\n0", "Urgent\n6"])
        #expect(FolderColor.setting(nil, in: ["Red\n6"]) == [])
        #expect(FolderColor.setting(nil, in: []) == [])
    }

    @Test("choosing twice gives the same list")
    func idempotent() {
        let once = FolderColor.setting(.purple, in: ["Work\n0", "Red\n6"])
        #expect(FolderColor.setting(.purple, in: once) == once)
        let none = FolderColor.setting(nil, in: once)
        #expect(FolderColor.setting(nil, in: none) == none)
    }

    @Test("a folder with no tags gets just the colour")
    func fromNothing() {
        #expect(FolderColor.setting(.red, in: []) == ["Red\n6"])
    }

    @Test("standard names are recognised in every language the app knows, whatever digit they carry, and in English too")
    func localisedNames() {
        let german = StandardTags(names: ["", "Grau", "Grün", "Violett", "Blau", "Gelb", "Rot", "Orange"])
        let raws = ["Rot\n6", "Red\n6", "Blau", "Projekt\n0"]
        // both the German and the English standard names are standard colour tags
        #expect(FolderColor.setting(.green, in: raws, standard: german) == ["Projekt\n0", "Grün\n2"])
        #expect(FolderColor.isStandardColorTag("Rot\n6", standard: german))
        #expect(FolderColor.isStandardColorTag("rot\n0", standard: german))
        #expect(!FolderColor.isStandardColorTag("Projekt\n6", standard: german))
    }

    // MARK: what a menu says about several folders

    @Test("every folder with the same colour ticks it, different ones show a dash")
    func coverage() {
        #expect(FolderColor.coverage(of: [.red, .red]) == .all(.red))
        #expect(FolderColor.coverage(of: [.none, .none]) == .all(.none))
        #expect(FolderColor.coverage(of: [.red, .blue]) == .mixed)
        #expect(FolderColor.coverage(of: [.none, .blue]) == .mixed)
        #expect(FolderColor.coverage(of: []) == .unknown)
    }
}
