import AppKit
import SuperExplorerCore

/// Save As… (SV1): File ▸ Save As… (⇧⌘S) and the right-click line, for exactly one file or folder, open the system's save panel as a
/// sheet; Save writes a COPY under the chosen name, place and tags. The work is `FileOperations.saveAs` (Core), shown as a
/// transfer and recorded in the journal, so ⌘Z takes the copy away again (and puts back what it replaced).
final class SaveAsFeature: Feature {
    static let commandID = "file.save-as"

    override class func register(in app: AppRegistry) {
        let hasOne: @MainActor (CommandContext) -> Bool = { !$0.isEditingText && $0.selection.count == 1 }
        app.commands.add(
            Command(
                id: commandID, order: 61, title: String(localized: "Save As…"), keys: KeyChord("cmd+shift+s"),
                menu: .file(20, order: 2), symbol: "square.and.arrow.down", when: hasOne, run: { SaveAs.present($0) }))
        // Finder's second block (Get Info … Quick Look, Show Original) stays as Finder has it; this line closes the block
        app.contextMenuItems.add(
            .forCommand(
                commandID, id: "save-as.ctx", order: 7, group: ContextMenuGroup.file, symbol: "square.and.arrow.down",
                title: { _ in String(localized: "Save As…") }, when: { $0.selection.count == 1 }))

        app.testState.add(TestStateContribution(id: "save-as") { SaveAs.testState })

        // e2e only: the save panel runs in a process of its own, so the driver cannot type into it or press its buttons
        if AppServices.shared.environment.isE2E {
            app.commands.add(
                Command(
                    id: "save-as.test.confirm", order: 930, title: "Save As: press Save with the test's choice", run: { _ in SaveAs.testConfirm() }))
            app.commands.add(
                Command(id: "save-as.test.cancel", order: 931, title: "Save As: press Cancel (test)", run: { _ in SaveAs.testCancel() }))
        }
    }
}
