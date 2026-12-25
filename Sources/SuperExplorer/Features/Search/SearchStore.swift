import AppKit
import Observation
import ObjectiveC
import SuperExplorerCore

/// Everything search does in ONE window: it follows `PaneState.search` of every pane and, for each pane that has one, keeps a
/// `SearchSession` (the walk, its hits, their order). A pane with a session shows the results instead of its folder
/// (`SearchResultsViewController`, a `paneOverrides` contribution) and its `PaneEntries` carries the hits, so selection, Open,
/// Copy, Quick Look and the status bar work on them without knowing about search.
///
/// The model has the user's intent (`pane.search`: the text and the scope); this class turns it into a walk:
/// - typing starts a walk after 150 ms of quiet and cancels the one before it; a scope change, Show Hidden Files, the skip toggle
///   or a file operation search again at once; the old results stay on screen until the new walk's first batch replaces them;
/// - ending a search (Esc, an empty field, Back, navigating away) cancels the walk, puts the folder's listing back and restores the
///   selection the folder had.
@Observable
final class SearchStore {
    /// Quiet time after the last keystroke before a walk starts (Hap's `SEARCH_DEBOUNCE_MS`).
    static let debounce: Duration = .milliseconds(150)

    unowned let context: WindowContext
    private(set) var sessions: [PaneID: SearchSession] = [:]
    /// The scope the next search starts with, and what the field's menu ticks while nothing is typed.
    var defaultScope: SearchScope = .subfolders
    /// S2: what the next search matches (names, or names and the text inside files) and the filters it starts with — like the scope,
    /// kept per window in memory (`Features/SearchContents`).
    var defaultMatch: SearchMatch = .name
    var defaultFilters: [SearchFilter] = []
    /// "Skip node_modules, .git, build" (on by default).
    var skipHeavyFolders = true
    /// Bumped by a file operation: results that may have changed search again.
    private(set) var generation = 0

    @ObservationIgnored private var loop: ObservationLoop?
    @ObservationIgnored private var fieldBinder: SearchFieldBinder?
    @ObservationIgnored private var journalObserver: NSObjectProtocol?
    /// The text of the walk that last ran for a pane — tells a typed change (debounce) from a scope change (at once).
    @ObservationIgnored private var lastTypedQuery: [PaneID: String] = [:]

    init(context: WindowContext) {
        self.context = context
        loop = ObservationLoop { [weak self] in self?.follow() }
        journalObserver = NotificationCenter.default.addObserver(forName: FileJournal.didRecord, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.fileOperationHappened() }
        }
    }

    isolated deinit {
        loop?.cancel()
        if let journalObserver { NotificationCenter.default.removeObserver(journalObserver) }
    }

    /// The toolbar field's controller (it is the field's delegate, so something has to keep it).
    var binder: SearchFieldBinder {
        if let fieldBinder { return fieldBinder }
        let made = SearchFieldBinder(context: context)
        fieldBinder = made
        return made
    }

    // MARK: asking

    func session(for pane: PaneID) -> SearchSession? { sessions[pane] }

    /// The text of the search field changed (every keystroke, and the clear button): open, change or end the pane's search.
    func setQuery(_ text: String, in paneID: PaneID) {
        let current = context.model.pane(paneID)?.search
        var spec = current ?? SearchSpec(text: text, scope: defaultScope, match: defaultMatch, filters: defaultFilters)
        spec.text = text
        context.model.setSearch(paneID, spec)
    }

    func setScope(_ scope: SearchScope, in paneID: PaneID) {
        defaultScope = scope
        if let current = context.model.pane(paneID)?.search {
            var spec = current
            spec.scope = scope
            context.model.setSearch(paneID, spec)
        }
    }

    /// Esc, the clear button, Back: close the pane's search.
    func end(paneID: PaneID) { context.model.setSearch(paneID, nil) }

    // MARK: following the model

    /// Runs inside the observation loop: sessions follow the panes' `search`. Cheap when nothing relevant changed. A pane that is about to
    /// make another view calls it first (`PaneViewController`): two loops run in no fixed order, and the gallery that came back after a search
    /// found the hits still standing there and nothing selected — so it selected the first hit (X28).
    func follow() {
        let panes = context.model.state.tabs.flatMap(\.panes)
        let searching = Dictionary(uniqueKeysWithValues: panes.compactMap { $0.search == nil ? nil : ($0.id, $0) })

        for (id, session) in sessions where searching[id] == nil { finish(session) }

        for pane in panes {
            guard let spec = pane.search else { continue }
            let key = SearchRunKey(
                query: spec.trimmedText, scope: spec.scope, root: pane.path, includeHidden: pane.showHidden,
                skipHeavyFolders: skipHeavyFolders, generation: generation, match: spec.match, filters: spec.filters)
            if let session = sessions[pane.id] {
                session.spec = spec
                // the folder itself was renamed or moved (a pane follows it, U1): the search goes on there
                if session.root != pane.path { session.root = pane.path }
                if session.runKey != key { run(session, key: key) }
            } else {
                open(pane, spec: spec, key: key)
            }
        }
    }

    private func open(_ pane: PaneState, spec: SearchSpec, key: SearchRunKey) {
        let session = SearchSession(paneID: pane.id, root: pane.path, spec: spec, selectionBefore: pane.selection)
        session.onOrdered = { [weak self] session, replaced in self?.ordered(session, replaced: replaced) }
        sessions[pane.id] = session
        context.model.viewMakesRoom(pane.id, for: nil)
        // the pane shows results now: what was selected in the folder is not on screen any more
        context.model.paneEntries(pane.id).setOverride([])
        if !pane.selection.isEmpty { context.model.setSelection(pane.id, [], byUser: false) }
        run(session, key: key)
    }

    /// The search ended: the walk stops, the folder's listing comes back and the folder's selection with it.
    private func finish(_ session: SearchSession) {
        session.cancel()
        session.watcher = nil
        sessions[session.paneID] = nil
        lastTypedQuery[session.paneID] = nil
        let model = context.model
        // the keyboard was in the results (Back, the toolbar): it goes back to the folder's list, not to nowhere
        let hadKeyboard = (context.window?.firstResponder as? NSTableView)?.accessibilityIdentifier() == "search-results"
        defer { if hadKeyboard { focusPaneSoon() } }
        guard let pane = model.pane(session.paneID) else { return }
        model.paneEntries(pane.id).setOverride(nil)
        // navigating away (a result folder, the sidebar…) chose its own selection; closing the search in place gives the folder's back:
        // a result that sits directly in the folder stays selected, else what was selected before the search
        guard pane.path == session.root else { return }
        let kept = pane.selection.filter { $0.parentFolder == session.root }
        let restored = kept.isEmpty ? session.selectionBefore : kept
        if restored != pane.selection { model.setSelection(pane.id, restored, byUser: false) }
    }

    // MARK: walking

    private func run(_ session: SearchSession, key: SearchRunKey) {
        let typed = lastTypedQuery[session.paneID] != key.query
        lastTypedQuery[session.paneID] = key.query
        let previous = session.runKey
        session.cancel()
        session.runKey = key
        session.beginRun()
        // another scope or folder: the "Results by folder" filter named a folder of the old results
        if let previous, previous.scope != key.scope || previous.root != key.root { session.folderFilter = nil }
        // the tree is watched while its results are shown (This Mac has no tree to watch)
        if key.scope == .mac {
            session.watcher = nil
        } else if session.watcher?.root != key.root {
            session.watcher = SearchTreeWatcher(root: key.root) { [weak session] in
                guard let session else { return }
                Task { await session.dropVanished() }
            }
        }

        let delay: Duration = typed ? Self.debounce : .milliseconds(30)
        let request = SearchRequest(
            root: key.root, query: key.query, scope: key.scope, skipNames: key.skipHeavyFolders ? SearchEngine.defaultSkipNames : [],
            includeHidden: key.includeHidden, contents: key.match == .nameAndContents ? ContentSearchOptions() : nil, filters: key.filters)
        let home = AppServices.shared.environment.home
        session.task = Task { [weak session] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let session else { return }
            session.started()
            let stream: AsyncStream<SearchEvent>
            if key.scope == .mac {
                stream = SpotlightSearch.run(
                    query: key.query, includeHidden: request.includeHidden, skipNames: request.skipNames, home: home, maxResults: request.maxResults,
                    contents: request.contents, filters: request.filters)
            } else {
                stream = SearchEngine.run(request)
            }
            for await event in stream {
                if Task.isCancelled { return }
                switch event {
                case .hits(let batch): session.append(batch)
                case .finished(let summary): session.finish(summary)
                }
            }
        }
    }

    /// The hits of a session were (re)ordered: they are what the pane's entries are now.
    private func ordered(_ session: SearchSession, replaced: Bool) {
        guard sessions[session.paneID] === session, let pane = context.model.pane(session.paneID) else { return }
        let entries = session.entries
        context.model.paneEntries(pane.id).setOverride(entries)
        // a selected row that is not among the results any more (a new query, a trashed file) is dropped
        if replaced || session.status == .done, !pane.selection.isEmpty {
            let present = Set(entries.map(\.url))
            let kept = pane.selection.filter { present.contains($0) }
            if kept != pane.selection { context.model.setSelection(pane.id, kept, byUser: false) }
        }
    }

    private func fileOperationHappened() {
        guard !sessions.isEmpty else { return }
        generation += 1
    }
}

// MARK: one store per window

/// Only the address matters: the key of the associated object.
private var searchStoreKey: UInt8 = 0

extension WindowContext {
    /// This window's search (created on first use; it lives as long as the window's context).
    var search: SearchStore {
        if let store = objc_getAssociatedObject(self, &searchStoreKey) as? SearchStore { return store }
        let store = SearchStore(context: self)
        objc_setAssociatedObject(self, &searchStoreKey, store, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return store
    }
}
