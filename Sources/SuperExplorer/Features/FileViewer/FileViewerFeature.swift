import AppKit
import SuperExplorerCore

/// "Show in Finder" opens in Super Explorer (X7). One checkbox in Settings ▸ General (`FileViewerSettingsRows`) makes Super Explorer
/// the Mac's file viewer: the global `NSFileViewer` preference becomes this app's own bundle identifier, so another app's "Show in
/// Finder" / "Reveal in Finder" brings Super Explorer forward with a tab on the item's folder and the item selected (it arrives
/// through `application(_:open:)`, R1's `OpenFromOutside`). Unticking removes the key — only while it still names Super Explorer.
///
/// Test seam (only with `SE_E2E=1`): the real preference is never read or written; `<SE_USER_DATA>/e2e-file-viewer.json`
/// (`{"NSFileViewer": "<id>"}`, absent = no value) stands in for it, and `features.fileViewer` reports what the store holds.
final class FileViewerFeature: Feature {
    override class func register(in app: AppRegistry) {
        // the pane's own `onAppear` covers the pane being shown; this covers the window staying open while another app takes the setting
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { FileViewerStore.shared.refresh() }
        }
        app.testState.add(
            TestStateContribution(id: "fileViewer") {
                let store = FileViewerStore.shared
                let setting = store.setting
                let owner: String
                switch setting.owner {
                case .finder: owner = "finder"
                case .us: owner = "us"
                case .other: owner = "other"
                }
                return [
                    "ownID": store.ownID ?? NSNull(), "value": store.current ?? NSNull(), "owner": owner, "isOn": store.isOn,
                    "otherID": setting.otherID ?? NSNull(), "otherName": store.otherName ?? NSNull(), "source": store.kind,
                    "reads": store.reads, "writes": store.writes,
                ]
            })
    }
}
