import Foundation
import Testing

@testable import SuperExplorerCore

/// S1 — the walk, on real files: Hap's E5.1 fixture ("Projects" with nested matches and places a search must never look into).
@Suite("Search engine")
struct SearchEngineTests {
    /// Makes files (`name` ending in `/` = a folder) under a fresh temp folder; returns its root.
    static func makeTree(_ paths: [String], bytes: [String: Int] = [:]) throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("se-search-\(UUID().uuidString)", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for path in paths {
            let url = root.appendingPathComponent(path)
            if path.hasSuffix("/") {
                try fm.createDirectory(at: url, withIntermediateDirectories: true)
            } else {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(repeating: 120, count: bytes[path] ?? 1).write(to: url)
            }
        }
        return root.fileNormalized
    }

    struct Outcome {
        var hits: [SearchHit]
        var summary: SearchSummary
        var batches: [[SearchHit]]
        var relative: [String] { hits.map { relativePath($0) }.sorted() }
        func relativePath(_ hit: SearchHit) -> String { hit.relativeFolder.isEmpty ? hit.entry.name : hit.relativeFolder + "/" + hit.entry.name }
    }

    static func search(_ root: URL, _ query: String, scope: SearchScope = .subfolders, configure: (inout SearchRequest) -> Void = { _ in }) async -> Outcome {
        var request = SearchRequest(root: root, query: query, scope: scope)
        configure(&request)
        var outcome = Outcome(hits: [], summary: SearchSummary(), batches: [])
        for await event in SearchEngine.run(request) {
            switch event {
            case .hits(let batch):
                outcome.hits += batch
                outcome.batches.append(batch)
            case .finished(let summary):
                outcome.summary = summary
            }
        }
        return outcome
    }

    static let projects = [
        "api-server/src/auth/auth.service.ts", "api-server/src/auth/auth.controller.ts", "api-server/src/auth/jwt.guard.ts",
        "api-server/src/users/users.service.ts", "api-server/README.md",
        "web-app/app/(auth)/page.tsx", "web-app/middleware.ts", "mobile-app/lib/data/auth_repository.dart", "Authors.txt",
        // never searched: skipped folders at any depth, hidden entries
        "node_modules/auth.js", "node_modules/pkg/auth-lib.js", "api-server/node_modules/auth.js", "api-server/.git/auth-hook",
        "web-app/build/auth.o", "web-app/dist/auth.js", ".auth-secret",
    ]

    @Test func findsMatchesInSubfoldersAndNeverLooksInSkippedOrHiddenPlaces() async throws {
        let root = try Self.makeTree(Self.projects)
        defer { try? FileManager.default.removeItem(at: root) }
        let result = await Self.search(root, "auth")
        #expect(
            result.relative == [
                "Authors.txt", "api-server/src/auth", "api-server/src/auth/auth.controller.ts", "api-server/src/auth/auth.service.ts",
                "mobile-app/lib/data/auth_repository.dart", "web-app/app/(auth)",
            ].sorted())
        #expect(result.summary.total == 6 && !result.summary.truncated && !result.summary.cancelled)
        #expect(result.summary.foldersScanned >= 10)
        // every hit's URL is `<root>/<its trail>/<name>`, folders included
        for hit in result.hits { #expect(hit.entry.url.path == root.path + "/" + result.relativePath(hit)) }
        #expect(result.hits.first { $0.entry.name == "auth" }?.entry.isDirectory == true)
    }

    @Test func hitsCarryTheFolderTheyAreIn() async throws {
        let root = try Self.makeTree(Self.projects)
        defer { try? FileManager.default.removeItem(at: root) }
        let result = await Self.search(root, "auth.service")
        let hit = try #require(result.hits.first)
        #expect(result.hits.count == 1 && hit.relativeFolder == "api-server/src/auth" && hit.depth == 3)
        let top = await Self.search(root, "Authors.txt")
        #expect(top.hits.first?.relativeFolder == "")  // a hit directly in the root has no trail
    }

    @Test func hiddenEntriesAndSkippedFoldersAppearOnlyWhenAsked() async throws {
        let root = try Self.makeTree(Self.projects)
        defer { try? FileManager.default.removeItem(at: root) }
        let all = await Self.search(root, "auth") { $0.includeHidden = true; $0.skipNames = [] }
        #expect(all.relative.contains("api-server/.git/auth-hook") && all.relative.contains(".auth-secret"))
        #expect(all.relative.contains("node_modules/auth.js") && all.relative.contains("web-app/dist/auth.js"))
        // hidden shown but the skip list still on: .git and node_modules stay out
        let skipping = await Self.search(root, "auth") { $0.includeHidden = true }
        #expect(skipping.relative.contains(".auth-secret"))
        #expect(!skipping.relative.contains { $0.contains("node_modules") || $0.contains(".git/") || $0.contains("/build/") })
        // a query that starts with a dot is a deliberate look for hidden files
        let dotted = await Self.search(root, ".auth")
        #expect(dotted.relative == [".auth-secret"])
    }

    @Test func aFolderFlaggedHiddenIsSkippedLikeADotFolder() async throws {
        let root = try Self.makeTree(["Library/Caches/auth.cache", "Visible/auth.txt"])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(chflags(root.appendingPathComponent("Library").path, UInt32(UF_HIDDEN)) == 0)
        #expect(await Self.search(root, "auth").relative == ["Visible/auth.txt"])
        #expect(await Self.search(root, "auth") { $0.includeHidden = true }.relative == ["Library/Caches/auth.cache", "Visible/auth.txt"])
    }

    @Test func thisFolderOnlyLooksAtTheFoldersOwnEntries() async throws {
        let root = try Self.makeTree(Self.projects)
        defer { try? FileManager.default.removeItem(at: root) }
        let result = await Self.search(root, "auth", scope: .folder)
        #expect(result.relative == ["Authors.txt"])
        #expect(result.summary.foldersScanned == 1)
    }

    @Test func accentsAndCaseAreIgnoredWhateverUnicodeFormTheNameIsStoredIn() async throws {
        let nfd = "Résumé.pdf".decomposedStringWithCanonicalMapping
        let root = try Self.makeTree([
            "Docs/\(nfd)", "Docs/Übergröße.txt".precomposedStringWithCanonicalMapping, "Docs/naïve.md",
            "Docs/Sub/\("résumé-old.txt".decomposedStringWithCanonicalMapping)", "Docs/Sub/Straße.txt", "Docs/Notes.txt",
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let docs = root.appendingPathComponent("Docs")
        #expect(await Self.search(docs, "resume").hits.map(\.entry.name).sorted() == ["résumé-old.txt".decomposedStringWithCanonicalMapping, nfd].sorted())
        #expect(await Self.search(docs, "ubergr").hits.map(\.entry.name) == ["Übergröße.txt".precomposedStringWithCanonicalMapping])
        #expect(await Self.search(docs, "NAIVE").hits.map(\.entry.name) == ["naïve.md"])
        #expect(await Self.search(docs, "strasse").hits.map(\.entry.name) == ["Straße.txt"])
        #expect(await Self.search(docs, "RÉSUMÉ").hits.count == 2)
    }

    @Test func aPackageIsAFileItCanBeFoundButIsNeverSearchedInto() async throws {
        let root = try Self.makeTree(["Tools/Auth Helper.app/Contents/auth-inner.txt", "Tools/auth.txt", "Proj.xcodeproj/auth.pbxproj"])
        defer { try? FileManager.default.removeItem(at: root) }
        let result = await Self.search(root, "auth")
        #expect(result.relative == ["Tools/Auth Helper.app", "Tools/auth.txt"])
        let app = try #require(result.hits.first { $0.entry.name == "Auth Helper.app" })
        #expect(app.entry.isPackage && !app.entry.isDirectory)
    }

    @Test func symlinksAreNeverFollowed() async throws {
        let root = try Self.makeTree(["real/auth.txt", "other/x.txt"])
        defer { try? FileManager.default.removeItem(at: root) }
        // a loop and a link to a folder that holds a match: the walk must neither hang nor list the match twice
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("other/loop"), withDestinationURL: root)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("other/auth-link"), withDestinationURL: root.appendingPathComponent("real"))
        let result = await Self.search(root, "auth")
        #expect(result.relative == ["other/auth-link", "real/auth.txt"])
        #expect(result.hits.first { $0.entry.name == "auth-link" }?.entry.isSymlink == true)
    }

    @Test func anUnreadableFolderIsSkippedWithoutStoppingTheSearch() async throws {
        let root = try Self.makeTree(["locked/auth.txt", "open/auth.txt"])
        defer {
            chmod(root.appendingPathComponent("locked").path, 0o755)
            try? FileManager.default.removeItem(at: root)
        }
        chmod(root.appendingPathComponent("locked").path, 0o000)
        #expect(await Self.search(root, "auth").relative == ["open/auth.txt"])
    }

    @Test func theResultsAreCappedAndSayTheyWere() async throws {
        let root = try Self.makeTree((1...40).map { "match-\($0).txt" } + ["sub/match-x.txt"])
        defer { try? FileManager.default.removeItem(at: root) }
        let result = await Self.search(root, "match") { $0.maxResults = 10 }
        #expect(result.hits.count == 10 && result.summary.total == 10 && result.summary.truncated)
        let uncapped = await Self.search(root, "match")
        #expect(uncapped.summary.total == 41 && !uncapped.summary.truncated)
    }

    @Test func hitsStreamInBatchesAndTheShallowestComeFirst() async throws {
        let root = try Self.makeTree((1...30).map { "a/deep/deeper/hit-\($0).txt" } + (1...5).map { "hit-top-\($0).txt" })
        defer { try? FileManager.default.removeItem(at: root) }
        let result = await Self.search(root, "hit") { $0.batchSize = 4 }
        #expect(result.summary.total == 35)
        #expect(result.batches.count >= 9 && result.batches.allSatisfy { $0.count <= 4 })
        #expect(result.hits.prefix(5).allSatisfy { $0.relativeFolder.isEmpty })  // the root's own entries arrive first
        #expect(result.hits.map(\.depth) == result.hits.map(\.depth).sorted())  // breadth first
    }

    @Test func anExtraFilterDecidesWhatCountsAsAHit() async throws {
        let root = try Self.makeTree(["auth.txt", "auth.md", "sub/auth.swift"], bytes: ["auth.md": 5000])
        defer { try? FileManager.default.removeItem(at: root) }
        let big = await Self.search(root, "auth") { $0.accepts = { ($0.size ?? 0) > 1000 } }
        #expect(big.relative == ["auth.md"])
    }

    @Test func nothingOrOnlyAccentsFindsNothing() async throws {
        let root = try Self.makeTree(["a.txt", "b.txt"])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(await Self.search(root, "").hits.isEmpty)
        #expect(await Self.search(root, "  ").hits.isEmpty)
        #expect(await Self.search(root, "\u{0301}").hits.isEmpty)
    }

    @Test func aVanishedRootFinishesWithNothing() async {
        let missing = URL(fileURLWithPath: "/private/tmp/se-search-does-not-exist-\(UUID().uuidString)")
        let result = await Self.search(missing, "x")
        #expect(result.hits.isEmpty && result.summary.foldersScanned == 0)
    }

    @Test func cancellingStopsTheWalk() async throws {
        let root = try Self.makeTree((1...300).map { "d\($0 % 30)/e\($0 % 7)/file-\($0).txt" })
        defer { try? FileManager.default.removeItem(at: root) }
        let task = Task { () -> SearchSummary? in
            for await event in SearchEngine.run(SearchRequest(root: root, query: "file", batchSize: 1)) {
                if case .finished(let summary) = event { return summary }
                if Task.isCancelled { return nil }
            }
            return nil
        }
        task.cancel()
        let summary = await task.value
        #expect(summary == nil || summary?.cancelled == true || summary?.total == 300)  // stopped, or too quick to catch — never a hang
    }

    @Test func aBigTreeIsSearchedFast() async throws {
        // 24,000 files in 600 folders, three levels deep
        var paths: [String] = []
        for a in 0..<10 { for b in 0..<6 { for c in 0..<10 { for f in 0..<40 { paths.append("a\(a)/b\(b)/c\(c)/file-\(f)-\(a)\(b)\(c).dat") } } } }
        paths.append("a9/b5/c9/needle-in-a-haystack.txt")
        let root = try Self.makeTree(paths)
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = ContinuousClock()
        let started = clock.now
        let result = await Self.search(root, "haystack")
        let took = clock.now - started
        print("search of \(paths.count) files in \(result.summary.foldersScanned) folders took \(took)")
        #expect(result.relative == ["a9/b5/c9/needle-in-a-haystack.txt"])
        #expect(took < .seconds(5))
        #expect(result.summary.foldersScanned == 1 + 10 + 60 + 600)
    }
}

@Suite("Search ordering and wording")
struct SearchOrderingTests {
    private func hit(_ name: String, in folder: String = "", size: Int64? = 1, kind: String = "Plain text", modified: TimeInterval = 0) -> SearchHit {
        let root = "/p"
        let url = URL(fileURLWithPath: folder.isEmpty ? "\(root)/\(name)" : "\(root)/\(folder)/\(name)")
        return SearchHit(
            entry: FileEntry(url: url, isDirectory: false, size: size, modified: Date(timeIntervalSince1970: modified), kind: kind), relativeFolder: folder)
    }

    @Test func relevanceListsNamesThatStartWithTheQueryFirstThenShallowBeforeDeep() {
        let hits = [
            hit("the-auth.txt"), hit("auth.service.ts", in: "api/src/auth"), hit("Authors.txt"), hit("auth-note.md", in: "api"),
            hit("middleware-auth.ts", in: "web"),
        ]
        let order = SearchOrdering.sorted(hits, query: "auth").map(\.entry.name)
        #expect(order == ["Authors.txt", "auth-note.md", "auth.service.ts", "the-auth.txt", "middleware-auth.ts"])
    }

    @Test func relevanceIgnoresAccentsAndCase() {
        let hits = [hit("x-résumé.pdf"), hit("Résumé.pdf".decomposedStringWithCanonicalMapping, in: "a")]
        #expect(SearchOrdering.sorted(hits, query: "RESUME").map(\.entry.name).first == "Résumé.pdf".decomposedStringWithCanonicalMapping)
    }

    @Test func aColumnSortOrdersByThatColumnWithRelevanceAsTheTieBreak() {
        let hits = [
            hit("b.txt", size: 30, kind: "Plain text", modified: 20), hit("a.txt", in: "z", size: 10, kind: "PDF document", modified: 30),
            hit("c.txt", in: "m", size: nil, kind: "Folder", modified: 10),
        ]
        func names(_ column: SearchColumn, _ ascending: Bool) -> [String] {
            SearchOrdering.sorted(hits, query: "txt", sort: SearchSort(column, ascending: ascending)).map(\.entry.name)
        }
        #expect(names(.name, true) == ["a.txt", "b.txt", "c.txt"] && names(.name, false) == ["c.txt", "b.txt", "a.txt"])
        #expect(names(.size, true) == ["c.txt", "a.txt", "b.txt"])  // an unknown size (a folder) sorts first, ascending
        #expect(names(.dateModified, true) == ["c.txt", "b.txt", "a.txt"])
        #expect(names(.kind, true) == ["c.txt", "a.txt", "b.txt"])  // Folder < PDF document < Plain text
        #expect(names(.folder, true) == ["b.txt", "c.txt", "a.txt"])  // "" < "m" < "z"
    }

    @Test func resultsByFolderCountTheTopLevelFolders() {
        let hits = [hit("1", in: "api/src"), hit("2", in: "api"), hit("3", in: "web/app"), hit("4"), hit("5", in: "api/src/x"), hit("6", in: "mobile")]
        let top = SearchOrdering.topFolders(hits)
        #expect(top.map(\.name) == ["api", "mobile", "web"] && top.map(\.count) == [3, 1, 1])
        #expect(SearchOrdering.topFolder(of: hit("4")) == nil)
    }

    @Test func theWordsFollowTheArtboard() {
        let us = Locale(identifier: "en_US")
        #expect(SearchLabels.header(total: 12, truncated: false, rootName: "Downloads", scope: .subfolders, locale: us) == "12 results in Downloads + subfolders")
        #expect(SearchLabels.header(total: 1, truncated: false, rootName: "Downloads", scope: .folder, locale: us) == "1 result in Downloads")
        #expect(SearchLabels.header(total: 5000, truncated: true, rootName: "Projects", scope: .subfolders, locale: us) == "5,000+ results in Projects + subfolders")
        #expect(SearchLabels.header(total: 0, truncated: false, rootName: "Projects", scope: .mac, locale: us) == "0 results on this Mac")
        #expect(SearchLabels.placeholder(rootName: "Downloads", scope: .subfolders) == "Search in Downloads + subfolders")
        #expect(SearchLabels.placeholder(rootName: "Downloads", scope: .mac) == "Search This Mac")
        #expect(SearchLabels.folderTrail(relativeFolder: "api-server/src/auth", rootName: "Projects") == "api-server › src › auth")
        #expect(SearchLabels.folderTrail(relativeFolder: "", rootName: "Projects") == "Projects")
        #expect(SearchLabels.indexed(foldersScanned: 215, locale: us) == "Indexed 214 subfolders")
        #expect(SearchLabels.indexed(foldersScanned: 2, locale: us) == "Indexed 1 subfolder")
        #expect(SearchLabels.cappedNote(shown: 5000, locale: us).hasPrefix("Showing the first 5,000 results"))
        let home = URL(fileURLWithPath: "/Users/me")
        #expect(SearchLabels.location(of: URL(fileURLWithPath: "/Users/me/Projects/app"), home: home) == "~ › Projects › app")
        #expect(SearchLabels.location(of: URL(fileURLWithPath: "/Applications"), home: home) == "Applications")
        #expect(SearchLabels.location(of: URL(fileURLWithPath: "/Users/me"), home: home) == "~")
    }
}
