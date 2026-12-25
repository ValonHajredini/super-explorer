import SuperExplorerCore

/// What the test driver sees of the views that follow the model (`ObservationLoop`): how often they ran, by the place in the code that
/// made them. While nothing happens none of these numbers grows (X28).
final class LoopsFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.testState.add(
            TestStateContribution(id: "loops") {
                let runs = ObservationLoop.runs
                return ["runs": runs, "total": runs.values.reduce(0, +), "slowed": ObservationLoop.slowed] as [String: Any]
            })
    }
}
