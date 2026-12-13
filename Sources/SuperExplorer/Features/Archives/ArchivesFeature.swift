import AppKit
import SuperExplorerCore

/// ZIP archives (P4): the preview pane looks inside one without extracting it (`ZipPreviewViewController`), and Extract Here /
/// Extract To… (File menu, right-click menu, the buttons under the list) unpack it as a transfer that ⌘Z undoes.
final class ArchivesFeature: Feature {
    override class func register(in app: AppRegistry) {
        // the preview: a ZIP by extension (zip, jar, epub, apk… — `ZipNames.extensions`); Office documents keep their own previews
        app.previewRenderers.add(
            PreviewRendererContribution(
                id: "preview.archive", order: 20,
                match: { entry in !entry.isDirectoryOnDisk && ZipNames.isArchiveExtension(entry.ext) ? 20 : 0 },
                make: { entry in ZipPreviewViewController(entry: entry) }))

        let isArchiveSelection: @MainActor (CommandContext) -> Bool = { ctx in
            !ctx.isEditingText && !ArchiveExtractRunner.archives(in: ctx.selection).isEmpty
        }
        // File ▸ Extract Here / Extract To… sit under Make Alias (the file block); they are not in the menu while the selection is no archive
        app.commands.add(
            Command(
                id: "archive.extract-here", order: 86, title: String(localized: "Extract Here"), menu: .file(20, order: 4), symbol: "archivebox",
                when: isArchiveSelection, menuHidden: { !isArchiveSelection($0) },
                run: { ArchiveExtractRunner.extractHere(ArchiveExtractRunner.archives(in: $0.selection), ctx: $0) }))
        app.commands.add(
            Command(
                id: "archive.extract-to", order: 87, title: String(localized: "Extract To…"), menu: .file(20, order: 5), symbol: "folder",
                when: isArchiveSelection, menuHidden: { !isArchiveSelection($0) },
                run: { ArchiveExtractRunner.extractTo(ArchiveExtractRunner.archives(in: $0.selection), ctx: $0) }))

        // the right-click menu: Finder's second block (Get Info · Rename · Compress · Duplicate · Make Alias …) — Extract goes by Compress
        app.contextMenuItems.add(
            ContextMenuContribution(
                id: "archive.ctx.extract-here", order: 3, group: ContextMenuGroup.file, title: { _ in String(localized: "Extract Here") },
                when: { !ArchiveExtractRunner.archives(in: $0.selection).isEmpty },
                run: { ArchiveExtractRunner.extractHere(ArchiveExtractRunner.archives(in: $0.selection), ctx: $0) }, symbol: "archivebox"))
        app.contextMenuItems.add(
            ContextMenuContribution(
                id: "archive.ctx.extract-to", order: 3, group: ContextMenuGroup.file, title: { _ in String(localized: "Extract To…") },
                when: { !ArchiveExtractRunner.archives(in: $0.selection).isEmpty },
                run: { ArchiveExtractRunner.extractTo(ArchiveExtractRunner.archives(in: $0.selection), ctx: $0) }, symbol: "folder"))

        app.testState.add(
            TestStateContribution(id: "archives") {
                let stats = ArchiveStats.shared
                return [
                    "listings": stats.listings, "listingsCancelled": stats.listingsCancelled, "liveRenderers": stats.liveRenderers,
                    "extractionsStarted": stats.extractionsStarted, "extractionsFinished": stats.extractionsFinished,
                    "extractionsCancelled": stats.extractionsCancelled,
                    "pickerAsked": stats.pickerAsked, "pickerStart": stats.pickerStart as Any? ?? NSNull(),
                    "pickerAnswer": stats.pickerAnswer as Any? ?? NSNull(),
                ] as [String: Any]
            })
    }
}
