import AppKit
import SuperExplorerCore

/// Share (I2; Hap's E18.1): AirDrop, Mail, Messages… through the system's share sheet, from File ▸ Share…, from the right-click
/// menu (the system's own item, in Finder's block — `ContextMenuFeature` / `ServicesSupport`) and from the icon in the preview
/// pane's header.
final class ShareFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.commands.add(
            Command(
                id: "file.share", order: 90, title: String(localized: "Share…"), menu: .file(20, order: 6), symbol: "square.and.arrow.up",
                when: { !$0.isEditingText && !$0.selection.isEmpty }, run: { SharePresenter.shared.share($0, atPointer: false) }))

        // left of Open Full Size, in the title's row; with nothing selected there is nothing to share
        app.previewActions.add(
            PreviewActionContribution(
                id: "share.preview", order: 5, placement: .header, title: String(localized: "Share"), symbol: "square.and.arrow.up",
                when: { !$0.selection.isEmpty }, run: { SharePresenter.shared.share($0, atPointer: true) }))

        if AppServices.shared.environment.isE2E {
            app.commands.add(
                Command(id: "share.probe", order: 922, title: "Show the real share picker for a moment", run: { SharePresenter.shared.probe($0) }))
        }

        app.testState.add(TestStateContribution(id: "share") { SharePresenter.shared.testState })
    }
}
