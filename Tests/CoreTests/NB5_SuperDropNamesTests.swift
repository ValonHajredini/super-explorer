import Foundation
import Testing

@testable import SuperExplorerCore

private func system(_ text: String) -> SuperDropSystem { SuperDropSystem(rawValue: text)! }

private func offer(for entries: [SuperDropEntry]) -> SuperDropOffer {
    var files = 0, folders = 0, tops = 0
    var size: Int64 = 0
    var items: [SuperDropOfferItem] = []
    for entry in entries {
        if entry.isFolder { folders += 1 } else { files += 1; size += entry.size }
        if !entry.path.contains("/") {
            tops += 1
            if items.count < SuperDropOffer.maxItems { items.append(.init(name: entry.path, isFolder: entry.isFolder)) }
        }
    }
    return SuperDropOffer(
        id: "0123456789abcdef0123456789abcdef", count: files, folders: folders, size: size, top: tops, items: items,
        largest: entries.filter { !$0.isFolder }.map(\.size).max() ?? 0)
}

private func entries(_ raw: [[String: Any]]) -> [SuperDropEntry] {
    raw.map { SuperDropEntry(path: $0["p"] as! String, size: ($0["s"] as? NSNumber)?.int64Value ?? 1, isFolder: ($0["d"] as? Bool) == true) }
}

@Suite("NB5 · the receiving name rules of both systems (the samples both apps run)")
struct NB5_SuperDropNameRulesTests {
    @Test func everyComponentVectorOfBothSystems() throws {
        let doc = try FrameSamples.load("names.json")
        let list = try #require(doc["components"] as? [[String: Any]])
        #expect(list.count >= 140)
        for item in list {
            let name = item["name"] as! String
            let rules = SuperDropNameRules(system: system(item["system"] as! String))
            let result = rules.component(item["input"] as! String, topLevel: item["topLevel"] as! Bool)
            #expect(result.name.unicodeScalars.map(\.value) == (item["output"] as! String).unicodeScalars.map(\.value), "\(item["system"]!): \(name)")
            #expect(result.changed == (item["changed"] as! Bool), "\(item["system"]!): \(name)")
        }
    }

    @Test func everyNumberVector() throws {
        let doc = try FrameSamples.load("names.json")
        for item in try #require(doc["numbers"] as? [[String: Any]]) {
            let rules = SuperDropNameRules(system: system(item["system"] as! String))
            let got = rules.numbered(item["name"] as! String, item["n"] as! Int, isFolder: item["isFolder"] as! Bool)
            #expect(got == (item["output"] as! String), "\(item["name"]!) \(item["n"]!)")
        }
    }

    @Test func everyListVector() throws {
        let doc = try FrameSamples.load("names.json")
        let lists = try #require(doc["lists"] as? [[String: Any]])
        #expect(lists.count >= 30)
        for item in lists {
            let name = "\(item["system"]!): \(item["name"]!)"
            let raw = entries(item["entries"] as! [[String: Any]])
            var list = SuperDropList(
                offer: offer(for: raw), rules: SuperDropNameRules(system: system(item["system"] as! String)), destinationLength: item["destinationLength"] as! Int)
            #expect(list.add(part: 0, entries: raw, last: true) == nil, "\(name)")
            #expect(list.entries.map(\.path) == (item["written"] as! [String]), "\(name)")
            #expect(list.changedCount == (item["changed"] as! [Bool]).filter { $0 }.count, "\(name)")
        }
    }

    @Test func theExampleOfTheStory() {
        // "Report: 3?.pdf" sent to Windows gets a legal Windows name, and the sender is told
        let raw = [SuperDropEntry(path: "Report: 3?.pdf", size: 5)]
        var list = SuperDropList(offer: offer(for: raw), rules: .windows)
        #expect(list.add(part: 0, entries: raw, last: true) == nil)
        #expect(list.entries.map(\.path) == ["Report_ 3_.pdf"])
        #expect(list.changedCount == 1 && list.changes == [SuperDropNameChange(from: "Report: 3?.pdf", to: "Report_ 3_.pdf")])
        // a Mac holds it as it is
        var mac = SuperDropList(offer: offer(for: raw), rules: .mac)
        #expect(mac.add(part: 0, entries: raw, last: true) == nil)
        #expect(mac.entries.map(\.path) == ["Report: 3?.pdf"] && mac.changedCount == 0)
    }

    @Test func aMacWritesWhatItCanHoldByteForByte() {
        let names = ["Cafe\u{301}.txt", "Café.txt", "a:b", "🌴 Holiday 👨‍👩‍👧.jpg", "  spaced  ", "trailing.", "CON", "a\u{200F}b", "a*b?c|d\"e<f>g"]
        for name in names {
            let result = SuperDropNameRules.mac.component(name, topLevel: false)
            #expect(result.name.unicodeScalars.elementsEqual(name.unicodeScalars) && !result.changed, "\(name.debugDescription)")
        }
    }

    @Test func aTopLevelNameLosesItsLeadingDotButANestedOneKeepsIt() {
        #expect(SuperDropNameRules.mac.component(".bashrc", topLevel: true).name == "bashrc")
        #expect(SuperDropNameRules.mac.component(".gitignore", topLevel: false) == (".gitignore", false))
        let raw = [SuperDropEntry(path: "proj", isFolder: true), SuperDropEntry(path: "proj/.gitignore", size: 1)]
        var list = SuperDropList(offer: offer(for: raw))
        #expect(list.add(part: 0, entries: raw, last: true) == nil)
        #expect(list.entries.map(\.path) == ["proj", "proj/.gitignore"] && list.changedCount == 0)
    }

    @Test func aNameOf300BytesIsCutOnACharacterAndKeepsItsExtension() {
        for rules in [SuperDropNameRules.mac, .windows] {
            let result = rules.component(String(repeating: "x", count: 296) + ".pdf", topLevel: false)
            #expect(result.changed && result.name.hasSuffix(".pdf") && rules.length(result.name) <= 255)
            let emoji = rules.component(String(repeating: "🌴", count: 200), topLevel: false)
            #expect(rules.length(emoji.name) <= 255 && emoji.name.unicodeScalars.allSatisfy { $0 == "🌴" })
        }
        // a Mac counts bytes, Windows counts UTF-16 units
        let wide = String(repeating: "日", count: 100)
        #expect(SuperDropNameRules.mac.component(wide, topLevel: false).changed)
        #expect(!SuperDropNameRules.windows.component(wide, topLevel: false).changed)
    }

    @Test func aCutOrATrimNeverLeavesAReservedStemOnWindows() {
        // review finding: `NUL` + 252 spaces + `xx` was cut to 255, the spaces were trimmed and `NUL` (a device) was left
        let w = SuperDropNameRules.windows
        for raw in ["NUL" + String(repeating: " ", count: 252) + "xx", "aux" + String(repeating: ".", count: 260), "COM1" + String(repeating: " ", count: 300) + ".pdf"] {
            let name = w.component(raw, topLevel: false).name
            #expect(name.hasPrefix("NUL_") || name.hasPrefix("aux_") || name.hasPrefix("COM1_"), "\(name.prefix(8))")
            #expect(w.length(name) <= 255)
        }
        #expect(w.component("NUL" + String(repeating: " ", count: 252) + "xx", topLevel: false).name == "NUL_")
        // the path budget cuts too (the limit never goes under 8)
        #expect(w.cut("NUL" + String(repeating: " ", count: 20) + "x", to: 8) == "NUL_")
        // a Mac keeps what it is given
        #expect(SuperDropNameRules.mac.component("NUL" + String(repeating: " ", count: 20), topLevel: false).changed == false)
    }

    @Test func noWindowsNameOfAnyShapeIsReservedForbiddenOrTrailing() {
        var rng = SystemRandomNumberGenerator()
        let pieces = ["CON", "NUL", "aux", "COM1", "LPT¹", " ", " ", ".", ".", "x", "日", "🌴", "\u{301}", "<", ":", "?", ".txt", "CONIN$", "\u{202E}", "    ", "..."]
        let w = SuperDropNameRules.windows
        for round in 0..<20_000 {
            var raw = ""
            for _ in 0..<Int.random(in: 1...(round % 20 == 0 ? 150 : 8), using: &rng) { raw += pieces.randomElement(using: &rng)! }
            let name = w.component(raw, topLevel: false).name
            let scalars = Array(name.unicodeScalars)
            let stemEnd = scalars.firstIndex(of: ".") ?? scalars.count
            var end = stemEnd
            while end > 0 && scalars[end - 1] == " " { end -= 1 }
            let stem = String(String.UnicodeScalarView(scalars[..<end].map { $0.value >= 0x61 && $0.value <= 0x7A ? Unicode.Scalar($0.value - 32)! : $0 }))
            #expect(!SuperDropNameRules.reservedStems.contains(stem), "\(raw.debugDescription) -> \(name.debugDescription)")
            #expect(!name.isEmpty && w.length(name) <= 255 && scalars.last != "." && scalars.last != " ")
            #expect(!scalars.contains { SuperDropNameRules.windowsForbidden.contains($0) })
        }
    }

    @Test func twoEntriesThatAreOneAreNumberedNotRefused() {
        for names in [["A.txt", "a.txt"], ["é", "e\u{301}"], ["ß.txt", "ss.txt"], ["ﬁle", "file"], [".x", "x"]] {
            let raw = names.map { SuperDropEntry(path: $0, size: 1) }
            var list = SuperDropList(offer: offer(for: raw))
            let refusal = list.add(part: 0, entries: raw, last: true)
            #expect(refusal == nil, "\(names): \(String(describing: refusal))")
            #expect(list.entries.count == 2 && list.entries[0].path != list.entries[1].path, "\(names) \(list.entries.map(\.path))")
            #expect(list.entries[1].path.hasSuffix(" 2") || list.entries[1].path.contains(" 2."), "\(names): \(list.entries[1].path)")
            #expect(list.changedCount >= 1)
        }
    }

    @Test func theSameRawPathTwiceIsStillRefused() {
        let raw = [SuperDropEntry(path: "a", size: 1), SuperDropEntry(path: "a", size: 1)]
        var list = SuperDropList(offer: offer(for: raw))
        #expect(list.add(part: 0, entries: raw, last: true) == .duplicate)
    }

    @Test func hostilePathsAreRefusedOnBothSystems() throws {
        let doc = try FrameSamples.load("paths.json")
        for rules in [SuperDropNameRules.mac, .windows] {
            for item in try #require(doc["refused"] as? [[String: Any]]) {
                let list = entries(item["entries"] as! [[String: Any]])
                var accumulator = SuperDropList(offer: offer(for: list), rules: rules)
                #expect(accumulator.add(part: 0, entries: list, last: true) != nil, "\(rules.system): \(item["name"]!) was accepted")
            }
        }
    }

    @Test func aPathTooLongForTheReceiverIsShortenedNeverRefused() {
        // a destination that leaves little room: the names shrink to fit, and that counts as changed
        var raw: [SuperDropEntry] = []
        var path = ""
        for level in 0..<4 {
            path += (path.isEmpty ? "" : "/") + "d\(level)" + String(repeating: "m", count: 178)
            raw.append(SuperDropEntry(path: path, isFolder: true))
        }
        raw.append(SuperDropEntry(path: path + "/" + String(repeating: "f", count: 146) + ".dat", size: 3))
        for rules in [SuperDropNameRules.mac, .windows] {
            var list = SuperDropList(offer: offer(for: raw), rules: rules, destinationLength: rules.system == .mac ? 400 : 100)
            let refusal = list.add(part: 0, entries: raw, last: true)
            #expect(refusal == nil, "\(rules.system): \(String(describing: refusal))")
            #expect(list.changedCount > 0)
            for entry in list.entries {
                let units = entry.components.reduce(entry.components.count - 1) { $0 + rules.length($1) }
                #expect(units + (rules.system == .mac ? 400 : 100) + 1 <= SuperDropNameRules.maxPath(of: rules.system), "\(rules.system): \(units)")
                #expect(entry.components.allSatisfy { rules.length($0) <= 255 })
            }
        }
    }

    @Test func reportedChangesStopAtOneHundred() {
        let raw = (0..<250).map { SuperDropEntry(path: "a\($0):b", size: 1) }
        var list = SuperDropList(offer: offer(for: raw), rules: .windows)
        #expect(list.add(part: 0, entries: raw, last: true) == nil)
        #expect(list.changedCount == 250 && list.changes.count == SuperDropList.maxReported)
        #expect(list.changes[0] == SuperDropNameChange(from: "a0:b", to: "a0_b"))
    }
}

@Suite("NB5 · sizes before sending, and the report after")
struct NB5_SuperDropSizeAndReportTests {
    static let id = "0123456789abcdef0123456789abcdef"

    private func offer(largest: Int64, size: Int64) -> SuperDropOffer {
        SuperDropOffer(id: Self.id, count: 1, folders: 0, size: size, top: 1, items: [.init(name: "big.iso")], largest: largest)
    }

    private func start(_ machine: inout SuperDropReceiveMachine) {
        _ = machine.handle(.start)
        _ = machine.handle(.received(.hello(versions: [1], name: "A", os: "mac")))
    }

    @Test func aFileOverTheVolumesLimitIsDeclinedBeforeTheQuestionOrAnyByte() {
        var machine = SuperDropReceiveMachine(helloName: "OFFICE-PC", os: "windows", freeBytes: nil, maxFileSize: 4_294_967_295)
        start(&machine)
        let big = offer(largest: 5_368_709_120, size: 5_368_709_120)
        let actions = machine.handle(.received(.offer(big)))
        #expect(actions.contains(.send(.decline(id: Self.id, reason: .size, max: 4_294_967_295))))
        #expect(actions.contains(.finish(.tooLarge(max: 4_294_967_295))))
        #expect(machine.phase == .finished)
    }

    @Test func aFileTheVolumeCanNeverHoldIsSaidBeforeNotEnoughSpace() {
        // little free space AND a file over the limit: the more specific reason wins
        var machine = SuperDropReceiveMachine(helloName: "OFFICE-PC", os: "windows", freeBytes: 1_000, maxFileSize: 4_294_967_295)
        start(&machine)
        let actions = machine.handle(.received(.offer(offer(largest: 5_368_709_120, size: 5_368_709_120))))
        #expect(actions.contains(.send(.decline(id: Self.id, reason: .size, max: 4_294_967_295))))
        #expect(!actions.contains(.send(.decline(id: Self.id, reason: .space))))
        #expect(actions.contains(.finish(.tooLarge(max: 4_294_967_295))))
    }

    @Test func aFileThatFitsIsAsked() {
        var machine = SuperDropReceiveMachine(helloName: "B", os: "mac", freeBytes: nil, maxFileSize: 4_294_967_295)
        start(&machine)
        let actions = machine.handle(.received(.offer(offer(largest: 4_294_967_295, size: 4_294_967_295))))
        #expect(actions.contains { if case .ask = $0 { true } else { false } })
        #expect(!actions.contains { if case .finish = $0 { true } else { false } })
    }

    @Test func aSenderThatDidNotSayLargestIsCheckedAgainstTheList() {
        var machine = SuperDropReceiveMachine(helloName: "B", os: "mac", freeBytes: nil, maxFileSize: 1000)
        start(&machine)
        let old = SuperDropOffer(id: Self.id, count: 1, folders: 0, size: 5000, top: 1, items: [.init(name: "big.iso")])  // no `largest`
        _ = machine.handle(.received(.offer(old)))
        let actions = machine.handle(.received(.list(id: Self.id, part: 0, entries: [SuperDropEntry(path: "big.iso", size: 5000)], last: true)))
        #expect(actions.contains(.send(.decline(id: Self.id, reason: .size, max: 1000))))
    }

    @Test func theSenderLearnsTheLimit() {
        var sender = SuperDropSendMachine(offer: offer(largest: 5_000_000_000, size: 5_000_000_000), helloName: "A", os: "mac")
        _ = sender.handle(.start)
        _ = sender.handle(.received(.hello(versions: [1], name: "OFFICE-PC", os: "windows")))
        _ = sender.handle(.received(.decline(id: Self.id, reason: .size, max: 4_294_967_295)))
        #expect(sender.outcome == .tooLarge(max: 4_294_967_295))
    }

    @Test func theSavedMessageCarriesTheReportAndTheSenderKeepsIt() throws {
        let report = SuperDropNamesReport(count: 2, changes: [SuperDropNameChange(from: "Report: 3?.pdf", to: "Report_ 3_.pdf"), SuperDropNameChange(from: "A.txt", to: "a 2.txt")])
        let frame = SuperDropMessages.frame(.saved(id: Self.id, names: report))
        var reader = SuperDropFrameReader()
        reader.append(frame)
        guard case .success(.control(let json))? = reader.next(), case .success(let decoded) = SuperDropMessages.decode(json) else {
            Issue.record("did not decode")
            return
        }
        #expect(decoded == .saved(id: Self.id, names: report))
        // a saved with nothing changed has no `names`
        #expect(String(decoding: SuperDropMessages.frame(.saved(id: Self.id)), as: UTF8.self).contains("names") == false)
    }

    @Test func theReceiverSendsItsReportWithSaved() {
        var machine = SuperDropReceiveMachine(helloName: "OFFICE-PC", os: "windows", freeBytes: nil, rules: .windows)
        _ = machine.handle(.start)
        _ = machine.handle(.received(.hello(versions: [1], name: "A", os: "mac")))
        let raw = [SuperDropEntry(path: "Report: 3?.pdf", size: 10), SuperDropEntry(path: "ok.txt", size: 0)]
        let one = SuperDropOffer(id: Self.id, count: 2, folders: 0, size: 10, top: 2, items: raw.map { .init(name: $0.path) }, largest: 10)
        _ = machine.handle(.received(.offer(one)))
        _ = machine.handle(.received(.list(id: Self.id, part: 0, entries: raw, last: true)))
        #expect(machine.namesReport?.count == 1)
        _ = machine.handle(.userAccepted)
        _ = machine.handle(.received(.file(id: Self.id, index: 0)))
        _ = machine.handle(.dataReceived(offset: 0, count: 10))
        _ = machine.handle(.received(.fileEnd(id: Self.id, index: 0, sha256: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")))
        _ = machine.handle(.fileChecked(true))
        _ = machine.handle(.received(.file(id: Self.id, index: 1)))
        _ = machine.handle(.received(.fileEnd(id: Self.id, index: 1, sha256: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")))
        _ = machine.handle(.fileChecked(true))
        _ = machine.handle(.received(.done(id: Self.id)))
        let end = machine.handle(.verified(true))
        guard case .send(.saved(_, let names))? = end.first else {
            Issue.record("no saved")
            return
        }
        #expect(names?.count == 1 && names?.changes.first?.to == "Report_ 3_.pdf")
    }
}
