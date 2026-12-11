import AppKit
import E2EKit
import Foundation
import Testing

/// TR1 — A big copy shows its progress and can be cancelled. Every test launches the real `dist/Super Explorer.app` on a fixture. The
/// copies are slowed down by `SE_COPY_THROTTLE_MS` (honoured only under `SE_E2E=1`: a pause after every 256 KiB, and no clone), so a
/// few megabytes last long enough to watch, cancel and quit in. The app uses a private named pasteboard (`SE_PASTEBOARD`), never the
/// developer's clipboard.
@Suite("TR1 · Transfers: progress, Cancel, turns", .serialized)
struct TR1_TransfersTests {
    // MARK: helpers

    static let mib = 1024 * 1024

    static func env(throttle: Int = 60) -> [String: String] {
        ["SE_COPY_THROTTLE_MS": "\(throttle)", "SE_PASTEBOARD": "se.test.\(UUID().uuidString.prefix(8))"]
    }

    static func row(_ fx: Fixture, _ rel: String) -> String { "entry:\(fx.path(rel))" }

    static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    static func size(_ path: String) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue
    }

    /// Anything of a copy in progress (the hidden working folders `.se-copy-…`, `cp`'s placeholders) in `folder`.
    static func leftovers(in folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasPrefix(".se-copy") || $0.hasPrefix(".se-") }
    }

    /// Every name in `folder`, hidden ones included (a working folder `.se-copy-…` would show here).
    static func listing(_ folder: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted() }

    static func transfers(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("transfers") }

    static func select(_ app: SuperExplorerApp, _ fx: Fixture, _ names: [String]) async throws {
        for (i, name) in names.enumerated() {
            try await app.click(identifier: row(fx, name), modifiers: i == 0 ? [] : [.cmd])
        }
        let expected = Set(names)
        try await app.waitUntil("\(names) selected") { Set($0.pane.selectedNames) == expected }
    }

    /// Select `names` in the start folder, ⌘C, open `dest` and ⌘V there.
    static func copy(_ app: SuperExplorerApp, _ fx: Fixture, _ names: [String], into dest: String) async throws {
        try await select(app, fx, names)
        try await app.key("cmd+c")
        try await app.doubleClick(identifier: row(fx, dest))
        try await app.waitUntil("\(dest) is open") { $0.pane.path == fx.path(dest) }
        try await app.key("cmd+v")
    }

    /// Open the transfers popover the way the user does: a click on the toolbar's ring (it never opens by itself).
    static func openPopover(_ app: SuperExplorerApp) async throws {
        if try await transfers(app)["popoverShown"].bool != true { try await app.click(identifier: "toolbar.transfers.progress") }
        try await app.waitUntil("the popover is open") { $0.feature("transfers")["popoverShown"].bool == true }
    }

    /// Does `text` match `pattern` (a regular expression — sizes are written with the system's decimal separator)?
    static func says(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }

    static let waitingText = "Waiting for another transfer to finish…"

    /// Wait until every transfer is over (and the journal has recorded them).
    static func waitUntilIdle(_ app: SuperExplorerApp, timeout: TimeInterval = 20) async throws {
        try await app.waitUntil(timeout: timeout, "no transfer left") { $0.feature("transfers")["transfers"].array.isEmpty }
    }

    // MARK: progress

    @Test("A copy that takes a while shows its ring and its popover with the bytes, the file and the time; it ends tidy")
    func aSlowCopyShowsProgress() async throws {
        let fx = try Fixture.make(["Dst": .folder, "big.bin": .sized(6 * Self.mib)])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, env: Self.env()) { app in
            try await Self.copy(app, fx, ["big.bin"], into: "Dst")

            try await app.waitUntil("the transfer is shown") { $0.feature("transfers")["visible"].int == 1 }
            let first = try await Self.transfers(app)["transfers"][0]
            #expect(first["title"].string == "Copying 1 item to “Dst”")
            #expect(first["kind"].string == "copy")
            #expect(first["published"].bool == true, "an NSProgress is published for the system")
            #expect(first["current"].string == "big.bin" || first["current"].string == "")

            // the counters move, and the line says how far it is
            let before = first["bytesDone"].double ?? 0
            try await app.waitUntil("more bytes were written") { ($0.feature("transfers")["transfers"][0]["bytesDone"].double ?? 0) > before }
            try await app.waitUntil("the total is known") { $0.feature("transfers")["transfers"][0]["bytesTotal"].double == Double(6 * Self.mib) }
            let mid = try await Self.transfers(app)
            let line = mid["transfers"][0]["line"].string ?? ""
            #expect(Self.says(line, "of 6[.,]3 MB"), "the line reads '\(line)'")
            let fraction = try #require(mid["transfers"][0]["fraction"].double)
            #expect(fraction > 0 && fraction < 1)

            // the toolbar's ring is there and follows
            let button = try #require(mid["buttons"][0].object.isEmpty ? nil : mid["buttons"][0])
            #expect(button["hidden"].bool == false)
            #expect(button["ring"].double != nil)

            // the popover stays out of the way until it is asked for (the keyboard stays in the list); a click on the ring opens it
            #expect(mid["popoverShown"].bool == false, "the popover did not open by itself")
            try await Self.openPopover(app)
            let elements = try await app.elements(target: "transfers")
            #expect(elements.text(identifier: "transfers.row.0.title") == "Copying 1 item to “Dst”")
            #expect(Self.says(elements.text(identifier: "transfers.row.0.line") ?? "", "of 6[.,]3 MB"))
            #expect(elements.with(identifier: "transfers.row.0.cancel") != nil)

            // it ends: the copy is whole, nothing of it is left behind, the ring and the popover are gone
            try await Self.waitUntilIdle(app)
            #expect(Self.size(fx.path("Dst/big.bin")) == 6 * Self.mib)
            #expect(Self.size(fx.path("big.bin")) == 6 * Self.mib, "the original stays")
            #expect(Self.leftovers(in: fx.path("Dst")).isEmpty)
            let after = try await Self.transfers(app)
            #expect(after["visible"].int == 0)
            #expect(after["buttons"][0]["hidden"].bool == true)
            try await app.waitUntil("the popover closed by itself") { $0.feature("transfers")["popoverShown"].bool == false }
            let journal = try await app.state().feature("fileops")["journal"].array
            #expect(journal.count == 1 && journal[0]["op"].string == "copy", "one journal entry: \(journal)")
        }
    }

    // MARK: cancel

    @Test("The × in the popover cancels at once: only the item in progress goes, what finished stays, nothing else is touched")
    func cancelKeepsFinishedItemsAndRemovesThePartialOne() async throws {
        let fx = try Fixture.make(["Dst": .folder, "Dst/keep.txt": "mine", "a-small.bin": .sized(1 * Self.mib), "b-big.bin": .sized(8 * Self.mib)])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, env: Self.env()) { app in
            try await Self.copy(app, fx, ["a-small.bin", "b-big.bin"], into: "Dst")
            try await app.waitUntil("the transfer is shown") { $0.feature("transfers")["visible"].int == 1 }
            try await Self.openPopover(app)
            // into the second (big) item
            try await app.waitUntil("the big item is being written") { ($0.feature("transfers")["transfers"][0]["bytesDone"].double ?? 0) > Double(Self.mib + 600 * 1024) }
            #expect(Self.exists(fx.path("Dst/a-small.bin")), "the first item has landed")

            let clicked = Date()
            try await app.click(identifier: "transfers.row.0.cancel", target: "transfers")
            try await Self.waitUntilIdle(app, timeout: 5)
            let took = Date().timeIntervalSince(clicked)
            #expect(took < 1.5, "Cancel stops promptly (\(took) s)")

            #expect(Self.size(fx.path("Dst/a-small.bin")) == Self.mib, "the finished item stays, whole")
            #expect(!Self.exists(fx.path("Dst/b-big.bin")), "the partial item is gone")
            #expect(Self.leftovers(in: fx.path("Dst")).isEmpty, "no working folder is left: \(Self.leftovers(in: fx.path("Dst")))")
            #expect(Self.exists(fx.path("Dst/keep.txt")), "what was there before is untouched")
            #expect(Self.size(fx.path("b-big.bin")) == 8 * Self.mib && Self.size(fx.path("a-small.bin")) == Self.mib, "the originals are untouched")

            let state = try await app.state()
            let journal = state.feature("fileops")["journal"].array
            #expect(journal.count == 1, "one entry: \(journal)")
            #expect(journal.first?["items"].array.count == 1 && journal.first?["items"][0]["to"].string?.hasSuffix("/Dst/a-small.bin") == true, "…for the finished item only")
            #expect(state.feature("fileops")["alerts"].array.isEmpty, "a cancel is not a failure: no alert")
            #expect(state.feature("transfers")["visible"].int == 0)
            try await app.waitUntil("the popover closed") { $0.feature("transfers")["popoverShown"].bool == false }
        }
    }

    @Test("A cancel before anything was written leaves the folder exactly as it was")
    func cancelOfASingleBigFileLeavesNothing() async throws {
        let fx = try Fixture.make(["Dst": .folder, "big.bin": .sized(8 * Self.mib)])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, env: Self.env()) { app in
            try await Self.copy(app, fx, ["big.bin"], into: "Dst")
            try await app.waitUntil("some bytes were written") { ($0.feature("transfers")["transfers"][0]["bytesDone"].double ?? 0) > 500 * 1024 }
            try await app.command("transfers.test.cancel-1")
            try await Self.waitUntilIdle(app, timeout: 5)
            #expect(try FileManager.default.contentsOfDirectory(atPath: fx.path("Dst")).isEmpty, "Dst is empty again")
            #expect(try await app.state().feature("fileops")["journal"].array.isEmpty, "nothing was done, nothing is journaled")
            #expect(Self.size(fx.path("big.bin")) == 8 * Self.mib)
        }
    }

    // MARK: turns

    @Test("Two pastes into the same folder take turns: the second waits, can be cancelled, and otherwise goes after the first")
    func overlappingTransfersTakeTurns() async throws {
        let fx = try Fixture.make(["Dst": .folder, "big.bin": .sized(4 * Self.mib)])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, env: Self.env()) { app in
            try await Self.copy(app, fx, ["big.bin"], into: "Dst")
            try await app.key("cmd+v")  // the same items into the same folder again
            try await app.waitUntil("both are shown, the second waits") {
                let rows = $0.feature("transfers")["transfers"].array
                return rows.count == 2 && rows[1]["visible"].bool == true && rows[1]["waiting"].bool == true
            }
            let rows = try await Self.transfers(app)["transfers"].array
            #expect(rows[1]["line"].string == Self.waitingText)
            #expect(rows[1]["bytesDone"].int == 0, "it has not copied a byte")
            #expect(rows[0]["waiting"].bool == false)

            // the waiting one shows its own Cancel in the popover and can be cancelled; the first goes on
            try await Self.openPopover(app)
            let elements = try await app.elements(target: "transfers")
            #expect(elements.text(identifier: "transfers.row.1.line") == Self.waitingText)
            try await app.click(identifier: "transfers.row.1.cancel", target: "transfers")
            try await app.waitUntil("only the first is left") { $0.feature("transfers")["transfers"].array.count == 1 }
            try await Self.waitUntilIdle(app)
            #expect(Self.size(fx.path("Dst/big.bin")) == 4 * Self.mib)
            #expect(try FileManager.default.contentsOfDirectory(atPath: fx.path("Dst")).sorted() == ["big.bin"], "no second copy")
            #expect(try await app.state().feature("fileops")["journal"].array.count == 1)
        }
    }

    @Test("A second paste that is not cancelled starts only after the first, and both land whole, in order")
    func overlappingTransfersBothFinish() async throws {
        let fx = try Fixture.make(["Dst": .folder, "big.bin": .sized(3 * Self.mib)])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, env: Self.env()) { app in
            try await Self.copy(app, fx, ["big.bin"], into: "Dst")
            try await app.key("cmd+v")
            try await app.waitUntil("two transfers") { $0.feature("transfers")["transfers"].array.count == 2 }
            // while the first runs the second has not written a byte
            while true {
                let rows = try await Self.transfers(app)["transfers"].array
                if rows.count < 2 { break }
                #expect(rows[1]["bytesDone"].int == 0, "the second does not run beside the first")
                try await Task.sleep(for: .milliseconds(60))
            }
            try await Self.waitUntilIdle(app)
            #expect(try FileManager.default.contentsOfDirectory(atPath: fx.path("Dst")).sorted() == ["big 2.bin", "big.bin"])
            #expect(Self.size(fx.path("Dst/big.bin")) == 3 * Self.mib && Self.size(fx.path("Dst/big 2.bin")) == 3 * Self.mib)
            let journal = try await app.state().feature("fileops")["journal"].array
            #expect(journal.count == 2, "two entries, one per paste")
        }
    }

    @Test("Transfers that share no folder run side by side")
    func disjointTransfersRunTogether() async throws {
        let fx = try Fixture.make(["D1": .folder, "D2": .folder, "f1.bin": .sized(6 * Self.mib), "f2.bin": .sized(6 * Self.mib)])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, env: Self.env(throttle: 150)) { app in
            try await Self.copy(app, fx, ["f1.bin"], into: "D1")
            try await app.key("cmd+up")
            try await app.waitUntil("back in the start folder") { $0.pane.path == fx.path }
            try await Self.copy(app, fx, ["f2.bin"], into: "D2")
            try await app.waitUntil("both are shown and both write") {
                let rows = $0.feature("transfers")["transfers"].array
                return rows.count == 2 && rows.allSatisfy { $0["visible"].bool == true && ($0["bytesDone"].double ?? 0) > 0 }
            }
            let rows = try await Self.transfers(app)["transfers"].array
            #expect(rows.allSatisfy { $0["waiting"].bool == false }, "neither waits for the other")
            #expect(Set(rows.compactMap { $0["title"].string }) == ["Copying 1 item to “D1”", "Copying 1 item to “D2”"])
            try await app.command("transfers.test.cancel-1")
            try await app.command("transfers.test.cancel-1")
            try await Self.waitUntilIdle(app, timeout: 5)
        }
    }

    // MARK: quit and close

    @Test("⌘Q during a copy cancels it first: no half-written file and no working folder is left")
    func quitCancelsCleanly() async throws {
        let fx = try Fixture.make(["Dst": .folder, "big.bin": .sized(8 * Self.mib)])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, env: Self.env()) { app in
            try await Self.copy(app, fx, ["big.bin"], into: "Dst")
            try await app.waitUntil("some bytes were written") { ($0.feature("transfers")["transfers"][0]["bytesDone"].double ?? 0) > 600 * 1024 }
            let began = Date()
            await app.quit()
            let took = Date().timeIntervalSince(began)
            #expect(took < 4.5, "the quit was held for the cancel, not for the whole copy (\(took) s)")
            #expect(try FileManager.default.contentsOfDirectory(atPath: fx.path("Dst")).isEmpty, "Dst holds nothing: no partial file, no working folder")
            #expect(Self.size(fx.path("big.bin")) == 8 * Self.mib)
        }
    }

    @Test("Closing the window does not stop a transfer")
    func closingTheWindowKeepsTheTransferGoing() async throws {
        let fx = try Fixture.make(["Dst": .folder, "big.bin": .sized(5 * Self.mib)])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, env: Self.env()) { app in
            try await Self.copy(app, fx, ["big.bin"], into: "Dst")
            try await app.waitUntil("some bytes were written") { ($0.feature("transfers")["transfers"][0]["bytesDone"].double ?? 0) > 300 * 1024 }
            try await app.key("cmd+w")
            try await app.waitUntil("the window is closed") { $0.windows.isEmpty }
            #expect(try await Self.transfers(app)["transfers"].array.count == 1, "the transfer is still running")
            try await Self.waitUntilIdle(app)
            #expect(Self.size(fx.path("Dst/big.bin")) == 5 * Self.mib, "…and it finished whole")
            #expect(try await app.state().feature("fileops")["journal"].array.count == 1)
        }
    }

    // MARK: duplicate and quick copies

    /// A drop through D1's seam (`dragdrop.e2e-drop`: what AppKit hands the list during a native drag — a test cannot start one), as from Finder.
    static func drop(_ app: SuperExplorerApp, userData: Fixture, _ paths: [String], onto folder: String) async throws {
        let job: [String: Any] = ["urls": paths, "target": ["entry": folder], "source": "foreign", "phase": "drop"]
        try JSONSerialization.data(withJSONObject: job).write(to: URL(fileURLWithPath: userData.path("e2e-drop.json")))
        #expect(try await app.command("dragdrop.e2e-drop"))
        let outcome = try await app.state().feature("dragdrop")["e2e"]
        #expect(outcome["error"].string == nil, "the drop seam failed: \(outcome)")
    }

    @Test("A drop is a transfer too: a big file dropped from Finder shows its ring and row, and Cancel leaves no half file")
    func aDropIsATransferAndCanBeCancelled() async throws {
        let fx = try Fixture.make(["Dst": .folder, "Dst/mine.txt": "mine", "big.bin": .sized(6 * Self.mib), "small.txt": "small"])
        let home = try Fixture.makeHome()
        let userData = try Fixture.make([:], prefix: "se-fixture-userdata")
        defer { fx.delete(); home.delete(); userData.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData.path, env: Self.env()) { app in
            // a drag from Finder copies (D1's rules): small.txt lands first, then big.bin is written slowly
            try await Self.drop(app, userData: userData, [fx.path("small.txt"), fx.path("big.bin")], onto: fx.path("Dst"))
            try await app.waitUntil("the drop is a transfer that is shown") { $0.feature("transfers")["visible"].int == 1 }
            let row = try await Self.transfers(app)["transfers"][0]
            #expect(row["kind"].string == "copy")
            #expect(row["title"].string == "Copying 2 items to “Dst”")
            #expect(row["published"].bool == true)
            try await app.waitUntil("big.bin is being written") {
                ($0.feature("transfers")["transfers"][0]["bytesDone"].double ?? 0) > Double(600 * 1024)
            }
            #expect(try await Self.transfers(app)["buttons"][0]["hidden"].bool == false, "the ring is in the toolbar")

            try await app.command("transfers.test.cancel-1")
            try await Self.waitUntilIdle(app, timeout: 5)
            // what finished stays, the item in progress is gone, nothing half-written or hidden is left, the originals are whole
            #expect(Self.listing(fx.path("Dst")) == ["mine.txt", "small.txt"], "\(Self.listing(fx.path("Dst")))")
            #expect(Self.size(fx.path("big.bin")) == 6 * Self.mib)
            #expect(Self.exists(fx.path("small.txt")))
            let journal = try await app.state().feature("fileops")["journal"].array
            #expect(journal.count == 1 && journal[0]["op"].string == "copy", "only the finished item is journaled: \(journal)")
            #expect(try await Self.transfers(app)["buttons"][0]["hidden"].bool == true, "the ring goes when nothing is left")
        }
    }

    @Test("A duplicate is a transfer too")
    func duplicateShowsProgress() async throws {
        let fx = try Fixture.make(["big.bin": .sized(5 * Self.mib)])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, env: Self.env()) { app in
            try await Self.select(app, fx, ["big.bin"])
            try await app.key("cmd+d")
            try await app.waitUntil("the transfer is shown") { $0.feature("transfers")["visible"].int == 1 }
            let row = try await Self.transfers(app)["transfers"][0]
            #expect(row["title"].string == "Duplicating 1 item")
            #expect(row["kind"].string == "duplicate")
            try await Self.waitUntilIdle(app)
            #expect(Self.size(fx.path("big copy.bin")) == 5 * Self.mib)
            let journal = try await app.state().feature("fileops")["journal"].array
            #expect(journal.count == 1 && journal[0]["op"].string == "duplicate")
        }
    }

    @Test("A copy that is over in a moment never shows anything")
    func aQuickCopyNeverShows() async throws {
        // 1 MiB with a pause of 20 ms per 256 KiB: ~100 ms, long enough to be sampled, far below the 0.4 s a transfer needs to be shown
        let fx = try Fixture.make(["Dst": .folder, "quick.bin": .sized(Self.mib)])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, env: Self.env(throttle: 20)) { app in
            try await Self.copy(app, fx, ["quick.bin"], into: "Dst")
            var shown = false
            var sawIt = false
            let deadline = Date().addingTimeInterval(4)
            while !Self.exists(fx.path("Dst/quick.bin")), Date() < deadline {
                let state = try await Self.transfers(app)
                if state["visible"].int != 0 { shown = true }
                if !state["transfers"].array.isEmpty { sawIt = true }
                try await Task.sleep(for: .milliseconds(5))
            }
            try await Self.waitUntilIdle(app)
            #expect(Self.exists(fx.path("Dst/quick.bin")))
            #expect(sawIt, "the sampling did catch the transfer while it ran (so 'never shown' means something)")
            #expect(!shown, "nothing was shown for a copy that took no time")
            let after = try await Self.transfers(app)
            #expect(after["buttons"][0]["hidden"].bool == true && after["popoverShown"].bool == false)
        }
    }

    // MARK: screenshots

    /// Three transfers: two side by side (disjoint folders) and a third that waits for the first. The ring and the popover are shot.
    @Test("Screenshots: the ring in the toolbar and the popover, light and dark", arguments: [Appearance.light, Appearance.dark])
    func screenshots(appearance: Appearance) async throws {
        let suffix = appearance == .dark ? "-dark" : ""
        let fx = try Fixture.make([
            "Downloads": .folder, "Backup": .folder,
            "Holiday Photos.zip": .sized(10 * Self.mib), "Project Archive.bin": .sized(8 * Self.mib),
        ])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, appearance: appearance, env: Self.env(throttle: 130)) { app in
            try await Self.copy(app, fx, ["Holiday Photos.zip"], into: "Downloads")
            try await app.key("cmd+v")  // waits for the first: same folder
            try await app.key("cmd+up")
            try await app.waitUntil("back in the start folder") { $0.pane.path == fx.path }
            try await Self.copy(app, fx, ["Project Archive.bin"], into: "Backup")
            try await app.waitUntil("three transfers are shown, one waits") {
                let rows = $0.feature("transfers")["transfers"].array
                return rows.count == 3 && rows.allSatisfy { $0["visible"].bool == true } && rows.contains { $0["waiting"].bool == true }
                    && rows.filter { $0["waiting"].bool == false }.allSatisfy { ($0["bytesDone"].double ?? 0) > Double(2 * Self.mib) }
            }
            // the other way to it: Window ▸ Show Transfers
            if try await Self.transfers(app)["popoverShown"].bool != true { try await app.menu(["Window", "Show Transfers"]) }
            try await app.waitUntil("the popover is open") { $0.feature("transfers")["popoverShown"].bool == true }
            // the popover on its own, then the window with its ring (the popover put away again)
            try await app.screenshot("TR1-transfers\(suffix)", method: .inProcess, target: "transfers")
            try await app.menu(["Window", "Show Transfers"])
            try await app.waitUntil("the popover is closed") { $0.feature("transfers")["popoverShown"].bool == false }
            try await app.screenshot("TR1-transfers-toolbar\(suffix)")
            // the window as the system draws it (the flat in-process fallback has no glass and washed-out toolbar glyphs)
            let method = await app.lastScreenshotMethod
            let note = await app.lastScreenshotNote ?? ""
            #expect(method == .compositor || Display.flatScreenshotsAllowed, "TR1-transfers-toolbar\(suffix) was not taken by the compositor. \(note)")
            // end it quickly
            for _ in 0..<3 { try await app.command("transfers.test.cancel-1") }
            try await Self.waitUntilIdle(app, timeout: 8)
        }
    }
}
