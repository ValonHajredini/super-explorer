import AppKit
import Observation
import SuperExplorerCore

/// What the "Rename N Items" sheet edits and shows. The rules are `BatchRename` (Core); this holds the settings, the names found in
/// the folders (read off the main thread) and runs the rename.
@MainActor
@Observable
final class BatchRenameModel {
    let sources: [BatchRename.Source]
    let showsHidden: Bool
    var settings = BatchRename.Settings() {
        didSet {
            guard settings != oldValue else { return }
            failure = nil
            update()
        }
    }
    private(set) var previews: [BatchRename.Preview] = []
    private(set) var summary = BatchRename.summary([])
    /// `false` until the folders have been read: what is taken is not known yet.
    private(set) var isReady = false
    private(set) var isBusy = false
    /// What went wrong with the last try.
    private(set) var failure: String?

    /// A rename that could not be rolled back: the sheet's items are no longer where it says, so it renames nothing more.
    private(set) var isStranded = false

    @ObservationIgnored private var existing: [URL: [String]] = [:]
    @ObservationIgnored var onFinish: () -> Void = {}
    @ObservationIgnored private let context: CommandContext

    init(context: CommandContext) {
        self.context = context
        sources = context.selection.map { BatchRename.Source(url: $0.url, isFolder: $0.isDirectory, modified: $0.modified ?? Date()) }
        showsHidden = context.pane.showHidden
        update()
        reload()
    }

    var title: String { String(localized: "Rename \(sources.count) Items") }

    /// "4 of 4 will be renamed" · "1 conflict — fix it to rename" · "Nothing would change".
    var note: String {
        if !isReady { return String(localized: "Checking the folder…") }
        if summary.conflicts == 1 { return String(localized: "1 conflict — fix it to rename") }
        if summary.conflicts > 1 { return String(localized: "\(summary.conflicts) conflicts — fix them to rename") }
        if summary.changes == 0 { return String(localized: "Nothing would change") }
        return String(localized: "\(summary.changes) of \(sources.count) will be renamed")
    }

    var canRename: Bool { isReady && !isBusy && !isStranded && summary.canRename }

    private func update() {
        previews = BatchRename.preview(sources, settings, existing: existing, showsHidden: showsHidden)
        summary = BatchRename.summary(previews)
    }

    /// Read every name of the folders involved, hidden ones included.
    private func reload() {
        let folders = Array(Set(sources.map(\.folder)))
        isReady = false
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                var found: [URL: [String]] = [:]
                for folder in folders {
                    // a folder that cannot be read is believed empty: the rename itself never overwrites anyway
                    found[folder] = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
                }
                return found
            }.value
            existing = found
            isReady = true
            update()
        }
    }

    func rename() {
        guard canRename else { return }
        isBusy = true
        failure = nil
        let pairs = BatchRename.pairs(previews)
        let operations = AppServices.shared.fileOperations
        Task {
            let result = await Task.detached(priority: .userInitiated) { operations.renameMany(pairs) }.value
            // one entry for the whole batch: ⌘Z puts every name back in one step, and followers apply the moves together
            AppServices.shared.journal.record(.rename, items: result.items.isEmpty ? result.stranded : result.items)
            for folder in Set(sources.map(\.folder)) { AppServices.shared.directories.cached(folder)?.refresh() }
            isBusy = false
            guard let problem = result.failures.first else {
                onFinish()
                return
            }
            isStranded = !result.stranded.isEmpty
            failure = Self.describe(problem, stranded: result.stranded)
            reload()  // the name that got in the way shows up
        }
    }

    private static func describe(_ problem: FileOpFailure, stranded: [JournalItem]) -> String {
        // for a taken name the failure names the name that was wanted, not the item that wanted it
        let why =
            problem.reason == .nameTaken
            ? String(localized: "The name “\(problem.name)” is already taken.")
            : String(localized: "“\(problem.name)” couldn’t be renamed. \(problem.reason.sentence)")
        if stranded.isEmpty { return String(localized: "\(why) Nothing was changed.") }
        let left = stranded.map { item in
            String(localized: "“\(item.from?.lastPathComponent ?? "")” is now “\(item.to?.lastPathComponent ?? "")”")
        }
        return String(localized: "\(why) Not every item could be put back: \(left.joined(separator: ", ")).")
    }

    var testState: [String: Any] {
        [
            "title": title, "note": note, "canRename": canRename, "ready": isReady, "failure": failure as Any? ?? NSNull(),
            "mode": settings.mode.rawValue,
            "rows": previews.prefix(100).map { preview -> [String: Any] in
                ["old": preview.oldName, "new": preview.newName, "problem": preview.problem?.kind as Any? ?? NSNull()]
            },
        ]
    }
}
