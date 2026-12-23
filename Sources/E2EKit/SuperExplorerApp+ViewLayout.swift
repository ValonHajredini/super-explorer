import Foundation

/// X25: the toolbar's View and layout pull-down (`view-layout`). A native menu cannot be clicked (its tracking is modal), so a test
/// chooses a line through the driver's `toolbarMenu`, which runs the line exactly as a click on it would.
extension SuperExplorerApp {
    /// The pull-down's lines in order; a divider reads `""`.
    public func viewLayoutMenu() async throws -> [String] { try await toolbarMenu("view-layout") }

    /// Choose a line of the pull-down by its name: a view ("Icons", "List", "Columns", "Gallery" — the lines read "as Icons" …) or a
    /// layout ("Single Pane", "Split Right", "Split Down", "Four Panes").
    public func chooseInViewLayoutMenu(_ name: String) async throws {
        let titles = try await viewLayoutMenu()
        guard let index = titles.firstIndex(where: { $0 == name || $0 == "as \(name)" }) else {
            throw E2EError.notFound("a line '\(name)' in the View and layout menu: \(titles)")
        }
        try await toolbarMenu("view-layout", pick: index)
    }

    public func chooseView(_ name: String) async throws { try await chooseInViewLayoutMenu(name) }
    public func chooseLayout(_ name: String) async throws { try await chooseInViewLayoutMenu(name) }
}
