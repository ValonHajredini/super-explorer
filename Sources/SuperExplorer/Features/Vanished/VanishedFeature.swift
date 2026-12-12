import AppKit

/// A folder deleted — or renamed — from outside steps its pane back to the nearest surviving folder, or follows it (R1; Hap's
/// Q2.4 `vanished`). `VanishedHostController` (an overlay: one per window, no picture of its own but the notice) does the watching.
/// `SE_VANISHED_SETTLE_MS` (e2e only) changes the 600 ms the folder is left alone first.
final class VanishedFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.overlays.add(OverlayContribution(id: "vanished.host", order: 1000) { VanishedHostController(context: $0) })
        app.testState.add(TestStateContribution(id: "vanished") { VanishedHostController.testState })
    }
}
