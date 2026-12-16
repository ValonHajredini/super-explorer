import AppKit
import Observation
import SuperExplorerCore

/// The rows of the sidebar's Tags section: the seven standard colours (in the order of Finder's own list), Finder's other favourite
/// tags, then the tags with a name of their own that are in use (Spotlight's value list, most files first) — capped.
@Observable
final class TagSidebarModel {
    static let shared = TagSidebarModel()

    /// What the section lists, colours resolved. Read in the sidebar's body, so it stays current.
    private(set) var rows: [FinderTag]

    @ObservationIgnored private var inUse: [(name: String, count: Int)] = []
    /// Names written in this run: they show at once, before Spotlight has noticed them.
    @ObservationIgnored private var session: [String] = []
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var refreshAgain = false
    @ObservationIgnored private var probed = Set<String>()
    @ObservationIgnored private(set) var refreshes = 0

    private init() {
        rows = []
        rebuild()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// Finder's favourite tag names, in its order (`defaults read com.apple.finder FavoriteTagNames`); empty under e2e so a test never
    /// shows the developer's own tags.
    private func favouriteNames() -> [String] {
        if AppServices.shared.environment.isE2E { return [] }
        return (UserDefaults(suiteName: "com.apple.finder")?.array(forKey: "FavoriteTagNames") as? [String]) ?? []
    }

    private func rebuild() {
        let store = TagStore.shared
        var names = inUse
        for name in session where !names.contains(where: { TagNames.same($0.name, name) }) { names.append((name, 1)) }
        let new = TagSidebar.rows(standard: store.standard, favouriteNames: favouriteNames(), inUse: names) { store.color(named: $0) }
        if new != rows { rows = new }
    }

    /// Ask the index which tags are in use (Spotlight's aggregate — cheap), then rebuild the rows.
    func refresh() {
        guard !refreshing else { refreshAgain = true; return }
        refreshing = true
        refreshes += 1
        Task { [weak self] in
            let found = await TagIndexes.current.namesInUse()
            guard let self else { return }
            self.inUse = found
            self.rebuild()
            await self.learnColors()
            self.refreshing = false
            if self.refreshAgain {
                self.refreshAgain = false
                self.refresh()
            }
        }
    }

    /// Finder keeps no list of tag colours an app may read (see CLAUDE.md ▸ Tags): the colour of a tag with a name of its own is
    /// the digit its files carry. For each named tag in the sidebar whose colour is not known, one file that has it is read (one
    /// cheap query each, at most `TagSidebar.maxNamed`, every name once per run).
    private func learnColors() async {
        let store = TagStore.shared
        for tag in rows where tag.color == .none && !probed.contains(TagNames.fold(tag.name)) {
            probed.insert(TagNames.fold(tag.name))
            guard let url = await TagIndexes.current.files(tagged: tag.name, limit: 1).first else { continue }
            await store.learnColor(from: url)
        }
        rebuild()
    }

    /// A write added a named tag: list it now, and ask the index again once it has had time to notice.
    func tagsWereWritten(_ operation: TagStore.Operation) {
        switch operation {
        case .add(let tag): note(tag.name)
        case .set(let names): names.forEach(note)
        case .remove, .folderColor: break
        }
        rebuild()
        Task { [weak self] in
            // Spotlight indexes an xattr change a second or two later; the walk used under e2e is always current
            try? await Task.sleep(for: .milliseconds(TagIndexes.current.kind == "spotlight" ? 2500 : 50))
            self?.refresh()
        }
    }

    private func note(_ name: String) {
        guard TagStore.shared.standard.color(named: name) == .none, !session.contains(where: { TagNames.same($0, name) }) else { return }
        session.append(name)
    }

    /// Rows were rebuilt from what the store learned about colours.
    func colorsChanged() { rebuild() }
}
