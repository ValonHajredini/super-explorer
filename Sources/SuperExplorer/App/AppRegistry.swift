import AppKit
import SuperExplorerCore

/// Every contribution point of the app. Features fill it from `Feature.register(in:)`; the shell reads it.
final class AppRegistry {
    static let shared = AppRegistry()

    let sidebarSections = ContributionList<SidebarSectionContribution>()
    let toolbarItems = ContributionList<ToolbarItemContribution>()
    let bottomBars = ContributionList<BottomBarContribution>()
    let statusItems = ContributionList<StatusItemContribution>()
    let views = ContributionList<ViewContribution>()
    let paneOverrides = ContributionList<PaneOverrideContribution>()
    let paneTops = ContributionList<PaneTopContribution>()
    let paneGestures = ContributionList<PaneGestureContribution>()
    let entryFilters = ContributionList<EntryFilterContribution>()
    let previewRenderers = ContributionList<PreviewRendererContribution>()
    let previewActions = ContributionList<PreviewActionContribution>()
    let previewInfoRows = ContributionList<PreviewInfoRowContribution>()
    let previewSections = ContributionList<PreviewSectionContribution>()
    let inspectors = ContributionList<InspectorContribution>()
    let contextMenuItems = ContributionList<ContextMenuContribution>()
    let commands = ContributionList<Command>()
    let overlays = ContributionList<OverlayContribution>()
    let settingsPanes = ContributionList<SettingsPaneContribution>()
    let folderActions = ContributionList<FolderActionContribution>()
    let titleBarItems = ContributionList<TitleBarItemContribution>()
    let testState = ContributionList<TestStateContribution>()

    /// Register a view; a placeholder with the same id gives way to a real one — whichever registers first (features register
    /// in class-name order, so `ColumnViewFeature` / `IconViewFeature` come before `ViewSwitchFeature`'s placeholders).
    func addView(_ view: ViewContribution) {
        if view.isPlaceholder, let existing = views[view.id], !existing.isPlaceholder { return }
        views.add(view, replacing: { $0.isPlaceholder })
    }

    func command(_ id: String) -> Command? { commands[id] }

    func view(for mode: String) -> ViewContribution? { views[mode] }
}
