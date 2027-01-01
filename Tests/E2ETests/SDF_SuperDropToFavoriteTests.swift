import CoreGraphics
import E2EKit
import Foundation
import Testing

/// From the Super Drop map to a folder of the sidebar: the folder's files are on screen, every time and in every view.
@Suite("SDF · From Super Drop to a favorite", .serialized)
struct SuperDropToFavoriteTests {
    typealias M = SuperDropMapTests

    static func fill(_ home: Fixture) throws {
        for folder in ["Desktop", "Documents", "Downloads"] {
            for i in 0..<40 { try home.write("\(folder)/\(folder)-\(String(format: "%02d", i)).txt", "x") }
        }
    }

    /// Files drawn inside the window that belong to `folder`.
    static func shown(_ app: SuperExplorerApp, in folder: String) async throws -> Int {
        let width = try await app.state().focusedWindow?.width ?? 0
        return try await app.elements().filter {
            $0.identifier.hasPrefix("entry:\(folder)/") && $0.frame.width > 0 && $0.frame.minX >= 0 && $0.frame.maxX <= width && $0.frame.minY >= 0
        }.count
    }

    @Test("The files show after a click on a favorite, again and again", arguments: ["icon", "list", "column", "gallery"])
    func filesShow(view: String) async throws {
        let net = try M.Net()
        let ud = try M.userData()
        defer { net.delete(); try? FileManager.default.removeItem(at: ud) }
        try Self.fill(net.home)
        // the folders remember their view, as they do for somebody who uses the app
        let settings = ud.appendingPathComponent("settings", isDirectory: true)
        try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        let paths = ["Desktop", "Documents", "Downloads"].map { net.home.path($0) }
        let memory: [String: Any] = ["modes": Dictionary(uniqueKeysWithValues: paths.map { ($0, view) }), "order": paths]
        try JSONSerialization.data(withJSONObject: memory).write(to: settings.appendingPathComponent("folder-views.json"))

        let app = try await net.launch("STUDIO-MAC", userData: ud)
        do {
            var failures: [String] = []
            for round in 0..<3 {
                let folder = paths[round % 3]
                try await M.openMap(app)
                if round % 2 == 1 { try await Task.sleep(for: .milliseconds(700)) }
                try await app.click(identifier: "sidebar:\(folder)")
                let end = ContinuousClock.now + .seconds(4)
                var count = 0
                while ContinuousClock.now < end {
                    count = try await Self.shown(app, in: folder)
                    if count > 1 { break }
                    try await Task.sleep(for: .milliseconds(100))
                }
                if count <= 1 {
                    let s = try await app.state()
                    failures.append("round \(round): \(s.pane.path) \(s.pane.viewMode) names \(s.pane.visibleNames.count) load \(s.pane.json["loadState"]) grid \(s.feature("icon-view"))")
                    try await app.screenshot("SDF-empty-\(view)-\(round)")
                }
            }
            if let bar = try await app.element(identifier: "launcher.bar") { #expect(bar.frame.height < 120) }
            #expect(try await app.element(identifier: "launcher.add") != nil, "the Open here bar is back with the files")
            try await app.screenshot("SDF-super-drop-to-favorite-\(view)")
            #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
        } catch {
            await app.quit()
            throw error
        }
        await app.quit()
    }

    @Test("A tab that came back from the last session as the map shows the files, too")
    func afterARelaunch() async throws {
        let net = try M.Net()
        let ud = try M.userData()
        defer { net.delete(); try? FileManager.default.removeItem(at: ud) }
        try Self.fill(net.home)
        let first = try await net.launch("STUDIO-MAC", userData: ud)
        try await M.openMap(first)
        await first.quit()
        let app = try await net.launch("STUDIO-MAC", userData: ud)
        do {
            try await app.waitUntil("the map is back") { $0.pane.viewMode == "superdrop" }
            let folder = net.home.path("Documents")
            try await app.click(identifier: "sidebar:\(folder)")
            try await app.waitUntil("Documents is open") { $0.pane.path == folder }
            let end = ContinuousClock.now + .seconds(5)
            var count = 0
            while ContinuousClock.now < end, count <= 1 {
                count = try await Self.shown(app, in: folder)
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(count > 1)
        } catch {
            await app.quit()
            throw error
        }
        await app.quit()
    }
}
