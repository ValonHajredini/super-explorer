import AppKit
import SuperExplorerCore

/// New Folder (⇧⌘N), New Text / Markdown File (⌥⌘N), Rename (Return), Duplicate (⌘D) and Move to Trash (⌘⌫): File menu, the
/// right-click menu (Finder's grouping), key shortcuts and the test driver's commands. The work is `FileOperations` (Core);
/// `FileOpsRunner` shows it in the pane.
final class FileOpsFeature: Feature {
    override class func register(in app: AppRegistry) {
        // typing in a text field (the rename field, the path bar) owns the keys: a shortcut that would act on files is off then
        let canNew: @MainActor (CommandContext) -> Bool = { !$0.isEditingText && $0.pane.listsFolder }
        let hasSelection: @MainActor (CommandContext) -> Bool = { !$0.isEditingText && !$0.selection.isEmpty }

        app.commands.add(
            Command(
                id: "file.new-folder", order: 10, title: FileMenuTitles.newFolder, keys: KeyChord("cmd+shift+n"),
                menu: .file(5, order: 1), symbol: "folder.badge.plus", when: canNew, run: { FileOpsRunner.newFolder($0) }))
        app.commands.add(
            Command(
                id: "file.new-text-file", order: 11, title: FileMenuTitles.newTextFile, keys: KeyChord("cmd+opt+n"),
                menu: .file(5, order: 2), symbol: "doc.badge.plus", when: canNew, run: { FileOpsRunner.newFile(.text, $0) }))
        app.commands.add(
            Command(
                id: "file.new-markdown-file", order: 12, title: FileMenuTitles.newMarkdownFile,
                menu: .file(5, order: 3), symbol: "doc.badge.plus", when: canNew, run: { FileOpsRunner.newFile(.markdown, $0) }))

        // Return renames (Finder). It is ahead of `file.open`'s Return in the key router (lower `order`); ⌘O / ⌘↓ still open.
        app.commands.add(
            Command(
                id: "file.rename", order: 50, title: FileMenuTitles.rename, extraKeys: [KeyChord("return")!, KeyChord("enter")!],
                menu: .file(20, order: 1), symbol: "pencil", when: hasSelection,
                // several items: the line opens a sheet (I2's "Rename N Items"), so it says so with an ellipsis, as Finder does
                menuTitle: { $0.selection.count > 1 ? FileMenuTitles.renameMany : FileMenuTitles.rename },
                run: { FileOpsRunner.beginRename($0) }))
        app.commands.add(
            Command(
                id: "file.duplicate", order: 60, title: FileMenuTitles.duplicate, keys: KeyChord("cmd+d"),
                menu: .file(20, order: 2), symbol: "plus.square.on.square", when: hasSelection, run: { FileOpsRunner.duplicate($0) }))
        app.commands.add(
            Command(
                id: "file.trash", order: 70, title: FileMenuTitles.moveToTrash, keys: KeyChord("cmd+delete"),
                menu: .file(40, order: 1), symbol: "trash", when: hasSelection, run: { FileOpsRunner.trash($0) }))

        // the right-click menu: Finder's grouping (see CLAUDE.md for the group numbers)
        func add(
            _ id: String, order: Int, group: Int, _ title: @escaping @MainActor (CommandContext) -> String,
            when: @escaping @MainActor (CommandContext) -> Bool, run: @escaping @MainActor (CommandContext) -> Void, symbol: String? = nil
        ) {
            app.contextMenuItems.add(ContextMenuContribution(id: id, order: order, group: group, title: title, when: when, run: run, symbol: symbol))
        }
        add("fileops.ctx.new-folder", order: 1, group: 10, { _ in FileMenuTitles.newFolder }, when: { $0.selection.isEmpty }, run: { FileOpsRunner.newFolder($0) }, symbol: "folder.badge.plus")
        add("fileops.ctx.new-text", order: 2, group: 10, { _ in FileMenuTitles.newTextFile }, when: { $0.selection.isEmpty }, run: { FileOpsRunner.newFile(.text, $0) }, symbol: "doc.badge.plus")
        add("fileops.ctx.new-markdown", order: 3, group: 10, { _ in FileMenuTitles.newMarkdownFile }, when: { $0.selection.isEmpty }, run: { FileOpsRunner.newFile(.markdown, $0) }, symbol: "doc.badge.plus")
        // Finder's second block is Get Info 1 · Rename 2 · Compress 3 · Duplicate 4 · Make Alias 5 · Quick Look 6, and Move to Trash sits in the top block
        // right under Open (`ContextMenuGroup.trash`) — C1
        add("fileops.ctx.rename", order: 2, group: 20, { $0.selection.count > 1 ? FileMenuTitles.renameMany : FileMenuTitles.rename }, when: { !$0.selection.isEmpty }, run: { FileOpsRunner.beginRename($0) }, symbol: "pencil")
        add("fileops.ctx.duplicate", order: 4, group: 20, { _ in FileMenuTitles.duplicate }, when: { !$0.selection.isEmpty }, run: { FileOpsRunner.duplicate($0) }, symbol: "plus.square.on.square")
        add("fileops.ctx.trash", order: 1, group: ContextMenuGroup.trash, { _ in FileMenuTitles.moveToTrash }, when: { !$0.selection.isEmpty }, run: { FileOpsRunner.trash($0) }, symbol: "trash")

        // the sheets cannot be clicked by the driver: these press their buttons (test seam, see FileOpAlerts)
        for index in 0..<3 {
            app.commands.add(
                Command(
                    id: "fileops.alert.button-\(index + 1)", order: 900 + index, title: "Press alert button \(index + 1)",
                    when: { _ in index < (FileOpAlerts.shared.shown.first?.buttons.count ?? 0) },
                    run: { _ in FileOpAlerts.shared.press(index) }))
        }

        SlowClickRename.shared.install()

        // the hidden working folder of a copy in progress (`.se-copy-…`) is never listed, not even with hidden files shown:
        // it would flash in and out of the list with every paste
        app.entryFilters.add(
            EntryFilterContribution(id: "fileops.working-folders", order: 5) { pane in
                guard pane.showHidden else { return nil }  // a dot-file: not shown anyway
                return { entries in entries.filter { !($0.isDirectoryOnDisk && StagingLedger.isHolderName($0.name)) } }
            })

        app.testState.add(
            TestStateContribution(id: "fileops") {
                var state: [String: Any] = [
                    "journal": AppServices.shared.journal.entries.map { entry -> [String: Any] in
                        [
                            "id": entry.id, "op": entry.op.rawValue, "replay": entry.isReplay,
                            "items": entry.items.map { item -> [String: Any] in ["from": item.from?.path as Any? ?? NSNull(), "to": item.to?.path as Any? ?? NSNull()] },
                        ]
                    },
                    "alerts": FileOpAlerts.shared.history.map { ["title": $0.title, "detail": $0.detail] },
                    "trashSounds": TrashSound.shared.played,
                    "trashFolder": AppServices.shared.environment.trashDirectory?.path as Any? ?? NSNull(),
                ]
                state["alert"] = FileOpAlerts.shared.testState ?? NSNull()
                state["rename"] = InlineRename.testState ?? NSNull()
                // the whole right-click menu for the active pane's selection right now (the real menu is modal under test): built as a
                // right-click builds it (C1's `ContextMenuBuilder.build` — no popup is counted), titles top to bottom, "-" a divider, "⌥ …"
                // an alternate. Other stories read their lines here (LB1 Set Apps…, S1 Show in Enclosing Folder)
                let ctx = AppServices.shared.windows.focused?.context.commandContext()
                state["contextMenu"] = ctx.flatMap { ContextMenuBuilder.build(for: $0) }.map(ContextMenuBuilder.outline) ?? []
                return state
            })
    }
}
