import AppKit

/// The details list: the `views` contribution with id `list` (Name / Date Modified / Kind / Size), an `NSTableView`.
final class ListViewFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.addView(
            ViewContribution(
                id: "list", order: 20, label: String(localized: "List"), symbol: "list.bullet",
                factory: { ListViewController(context: $0) }))
    }
}
