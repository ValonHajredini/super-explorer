import AppKit
import SuperExplorerCore

/// X15 · A disk image installs itself. The work is `DiskImageInstaller`; "Open" reaches it through `LinkOpening`.
final class DiskImageFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.testState.add(
            TestStateContribution(id: "diskimage") {
                [
                    "busy": DiskImageInstaller.shared.isBusy,
                    "installed": DiskImageInstaller.shared.installed,
                    "passedOn": DiskImageInstaller.shared.passedOn,
                ]
            })
    }
}
