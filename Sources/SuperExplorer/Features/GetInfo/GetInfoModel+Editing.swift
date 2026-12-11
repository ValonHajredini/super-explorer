import AppKit
import SuperExplorerCore
import UniformTypeIdentifiers

// What the window lets the person change: the name, the extension's visibility, the comment, the lock, the permissions and the
// app a file opens with. Each edit runs off the main thread and says why in plain words when it cannot happen
// (`editError`, shown under the section it belongs to).

extension GetInfoModel {
    // MARK: name

    /// Return or leaving the field: rename with Finder's rules — an empty name puts the old one back, a name that starts with a dot
    /// and a changed extension each ask first, a taken name says so. The rename is one of the app's file operations, so it is
    /// journaled (⌘Z) and every pane follows it.
    func commitName() {
        isEditingName = false
        // Return and then the field losing focus (to the question's sheet, to another field) both land here: one rename at a time
        guard targets.count == 1, let facts, !isGone, !isResolvingName else { return }
        let typed = nameDraft
        // the target, not `facts`: right after a rename `facts` still describes the old path until the item is read again
        let url = targets[0]
        let old = url.lastPathComponent
        guard typed != old else { return }
        let isFolder = facts.isDirectory
        if let problem = FileNaming.problem(with: typed) {
            nameDraft = old
            if problem == .empty { return }  // nothing typed: Finder puts the old name back
            FileOpAlerts.shared.show(title: problem.message(for: typed), on: window)
            return
        }
        isResolvingName = true
        if let hiding = FileNaming.hidingName(from: old, to: typed, showsHidden: false) {
            FileOpAlerts.shared.show(
                title: hiding.question, detail: hiding.detail, buttons: [hiding.useTitle, hiding.cancelTitle], on: window
            ) { [weak self] button in
                guard let self else { return }
                if button == 0 {
                    self.askAboutExtensionThenRename(url, to: typed, isFolder: isFolder)
                } else {
                    self.isResolvingName = false
                    self.nameDraft = self.targets.first?.lastPathComponent ?? old
                }
            }
            return
        }
        askAboutExtensionThenRename(url, to: typed, isFolder: isFolder)
    }

    /// Escape in the field: the old name is back, nothing is renamed.
    func cancelNameEdit() {
        isEditingName = false
        nameDraft = facts?.name ?? nameDraft
    }

    private func askAboutExtensionThenRename(_ url: URL, to name: String, isFolder: Bool) {
        let old = url.lastPathComponent
        guard let change = FileNaming.extensionChange(from: old, to: name, isFolder: isFolder) else {
            performRename(url, to: name)
            return
        }
        // "Keep .pdf" is the default button, as in Finder: Return never changes what a file opens with by accident
        FileOpAlerts.shared.show(
            title: change.question, detail: change.detail, buttons: [change.keepTitle, change.useTitle], escapeIsLast: false,
            style: .informational, on: window
        ) { [weak self] button in
            if button == 0 {
                let kept = FileNaming.keepingExtension(of: old, in: name)
                if kept != old {
                    self?.performRename(url, to: kept)
                } else {
                    self?.isResolvingName = false
                    self?.nameDraft = old
                }
            } else {
                self?.performRename(url, to: name)
            }
        }
    }

    private func performRename(_ url: URL, to name: String) {
        let ops = services.fileOperations
        isResolvingName = true
        Task { [weak self] in
            let result = await Task.detached { ops.rename(url, to: name) }.value
            guard let self else { return }
            self.isResolvingName = false
            switch result {
            case .success(let renamed):
                self.services.journal.record(.rename, items: [JournalItem(from: url, to: renamed)])
                // the journal's note says the same; both ways land on one target (and an Inspector that moved on to another
                // item while the question was up stays where it is)
                if self.targets == [url] || self.targets == [renamed] {
                    self.retarget(to: renamed)
                    self.nameDraft = renamed.lastPathComponent
                }
                // the list shows the new name now, not when FSEvents says so (F1's rename does the same)
                self.services.directories.refresh(url.parentFolder)
            case .failure(let failure):
                self.nameDraft = self.targets.first?.lastPathComponent ?? url.lastPathComponent
                FileOpAlerts.shared.showFailures([failure], action: .rename, on: self.window)
            }
        }
    }

    /// The "Hide extension" checkbox: it is the file's own flag (`hasHiddenExtension`), so Finder and every list agree.
    func setHideExtension(_ hide: Bool) {
        guard let facts, facts.hasExtension, facts.hasHiddenExtension != hide else { return }
        write(in: .nameAndExtension) { url in
            var values = URLResourceValues()
            values.hasHiddenExtension = hide
            var target = url
            do { try target.setResourceValues(values) } catch { return GetInfoWriteFailure(code: Self.posixCode(of: error)) }
            return nil
        }
    }

    // MARK: comment

    /// Saves the comment when the field loses focus (Finder does the same): empty removes it.
    func commitComment() {
        isEditingComment = false
        guard targets.count == 1, let facts, commentDraft != comment else { return }
        let text = commentDraft
        let url = facts.url
        let token = generation
        Task { [weak self] in
            let (failure, saved) = await Self.saveComment(text, to: url)
            guard let self, self.generation == token else { return }
            self.showEditFailure(failure, in: .comments)
            if failure == nil {
                self.comment = saved
                self.commentsSaved += 1
            }
            self.commentDraft = self.comment
        }
    }

    /// Writes the comment and reads back what the file now says (both blocking: off the main thread).
    @concurrent static func saveComment(_ text: String, to url: URL) async -> (GetInfoWriteFailure?, String) {
        let failure = GetInfoComment.write(text, to: url)
        return (failure, GetInfoComment.read(url))
    }

    /// Says why an edit did not happen under the section it belongs to (`nil` = it worked: the line goes).
    func showEditFailure(_ failure: GetInfoWriteFailure?, in section: GetInfoSection) {
        editError = failure?.sentence
        editErrorSection = failure == nil ? nil : section
    }

    /// Whatever is typed but not yet saved (the window closes or the Inspector moves on): Finder keeps it.
    func commitPending() {
        if isEditingName, nameDraft != facts?.name { commitName() }
        if commentDraft != comment { commitComment() }
    }

    // MARK: lock and permissions

    func setLocked(_ locked: Bool) {
        guard let facts, facts.isLocked != locked else { return }
        write(in: .general) { url in
            var values = URLResourceValues()
            values.isUserImmutable = locked
            var target = url
            do { try target.setResourceValues(values) } catch { return GetInfoWriteFailure(code: Self.posixCode(of: error)) }
            return nil
        }
    }

    /// The Locked checkbox: only the owner (or root) may set or clear `uchg` — for anyone else it is dimmed, as in Finder.
    var canChangeLock: Bool {
        guard let facts else { return false }
        let user = self.user
        return user.uid == 0 || user.uid == facts.ownerID
    }

    var canChangePermissions: Bool {
        guard let facts, !facts.isSymlink else { return false }
        return GetInfoPermissions.canChange(user: user, ownerID: facts.ownerID, isLocked: facts.isLocked)
    }

    func setPrivilege(_ privilege: GetInfoPrivilege, for permissionClass: GetInfoPermissionClass) {
        guard canChangePermissions, let facts else { return }
        let new = GetInfoPermissions.setting(privilege, for: permissionClass, in: facts.mode, isFolder: facts.isDirectory)
        guard new != facts.mode else { return }
        write(in: .permissions) { url in
            chmod(url.path, mode_t(new)) == 0 ? nil : GetInfoWriteFailure(code: errno)
        }
    }

    /// Runs one blocking write off the main thread, says why when it fails (under `section`), and reads the item again.
    private func write(in section: GetInfoSection, _ change: @escaping @Sendable (URL) -> GetInfoWriteFailure?) {
        guard targets.count == 1, let url = facts?.url else { return }
        let token = generation
        Task { [weak self] in
            let failure = await Self.perform(change, on: url)
            guard let self, self.generation == token else { return }
            self.showEditFailure(failure, in: section)
            self.reloadNow()
        }
    }

    @concurrent static func perform(_ change: @Sendable (URL) -> GetInfoWriteFailure?, on url: URL) async -> GetInfoWriteFailure? {
        change(url)
    }

    nonisolated static func posixCode(of error: Error) -> Int32 {
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain { return Int32(ns.code) }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError, underlying.domain == NSPOSIXErrorDomain { return Int32(underlying.code) }
        switch ns.code {
        case NSFileWriteNoPermissionError, NSFileReadNoPermissionError: return EACCES
        case NSFileWriteVolumeReadOnlyError: return EROFS
        case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return ENOENT
        default: return EIO
        }
    }

    // MARK: open with

    /// The app this file alone opens with. Choosing the default app removes the per-file choice.
    func chooseApp(_ app: OpenWithApp) {
        guard let facts else { return }
        let binding = app.isDefault ? nil : GetInfoOpenWith.Binding(bundleIdentifier: app.bundleIdentifier, path: app.url.path)
        let url = facts.url
        let token = generation
        Task { [weak self] in
            let failure = await Self.saveBinding(binding, to: url)
            guard let self, self.generation == token else { return }
            self.showEditFailure(failure, in: .openWith)
            self.chosenAppID = failure == nil ? binding?.path : self.chosenAppID
            if let facts = self.facts { self.loadApps(for: facts) }
        }
    }

    @concurrent static func saveBinding(_ binding: GetInfoOpenWith.Binding?, to url: URL) async -> GetInfoWriteFailure? {
        GetInfoOpenWith.write(binding, to: url)
    }

    /// "Other…": the standard open panel on /Applications, as a sheet on the window.
    func chooseOtherApp() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose Application")
        panel.prompt = String(localized: "Choose")
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.chooseApp(Self.makeApp(url, isDefault: false))
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    /// The chosen (or default) app's name for the popup.
    var currentApp: OpenWithApp? {
        if let chosenAppID, let app = apps.first(where: { $0.id == chosenAppID }) { return app }
        return apps.first(where: \.isDefault) ?? apps.first
    }

    /// "Change All…": every file of this type opens with the chosen app from now on. Asks first, as Finder does.
    func askChangeAll() {
        guard let facts, let app = currentApp, let type = facts.contentType.flatMap({ UTType($0) }) else { return }
        let kind = facts.kind.isEmpty ? String(localized: "documents like this one") : String(localized: "all “\(facts.kind)” documents")
        FileOpAlerts.shared.show(
            title: String(localized: "Are you sure you want to change all documents like this one to open with “\(app.name)”?"),
            detail: String(localized: "This will change \(kind) to open with “\(app.name)”."),
            buttons: [String(localized: "Continue"), String(localized: "Cancel")], style: .informational, on: window
        ) { [weak self] button in
            guard button == 0 else { return }
            self?.changeAll(type: type, to: app)
        }
    }

    private func changeAll(type: UTType, to app: OpenWithApp) {
        // a test must never change what the developer's real documents open with: under e2e the request is only written down
        if services.environment.isE2E {
            changeAllRequests.append("\(type.identifier) -> \(app.url.path)")
            return
        }
        Task { [weak self] in
            do {
                try await NSWorkspace.shared.setDefaultApplication(at: app.url, toOpen: type)
                self?.changeAllRequests.append("\(type.identifier) -> \(app.url.path)")
                if let facts = self?.facts { self?.loadApps(for: facts) }
            } catch {
                let reason = (error as NSError).localizedDescription
                FileOpAlerts.shared.show(
                    title: String(localized: "The default app couldn’t be changed."), detail: reason, on: self?.window)
            }
        }
    }
}
