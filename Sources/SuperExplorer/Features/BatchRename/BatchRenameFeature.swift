import AppKit
import SuperExplorerCore

/// Rename many (I2; Hap's E2.7): Rename (Return, File ▸ Rename…, the right-click menu) with several items selected opens
/// "Rename N Items" (`BatchRenameSheet`). The command and its places are `FileOpsFeature`'s — one Rename, as in Finder — which
/// hands several items here.
final class BatchRenameFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.testState.add(
            TestStateContribution(id: "batchrename") {
                let sheet = AppServices.shared.windows.focused?.window?.attachedSheet != nil ? BatchRenamePresenter.model : nil
                return ["sheet": sheet?.testState as Any? ?? NSNull()]
            })
    }
}
