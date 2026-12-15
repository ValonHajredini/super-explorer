using SuperExplorer.Core;

namespace SuperExplorer.App.Extensibility;

/// <summary>The contribution points. The window only renders what is registered here.</summary>
public sealed class AppRegistry
{
    public ContributionList<Command> Commands { get; } = new();
    public ContributionList<SidebarSectionContribution> SidebarSections { get; } = new();
    public ContributionList<SidebarFooterContribution> SidebarFooters { get; } = new();
    public ContributionList<SidebarHeaderContribution> SidebarHeaders { get; } = new();
    public ContributionList<ViewContribution> Views { get; } = new();
    public ContributionList<PaneOverrideContribution> PaneOverrides { get; } = new();
    public ContributionList<StatusItemContribution> StatusItems { get; } = new();
    public ContributionList<TopBarContribution> TopBars { get; } = new();
    public ContributionList<PaneTopContribution> PaneTops { get; } = new();
    public ContributionList<OverlayContribution> Overlays { get; } = new();
    public ContributionList<ToolbarItemContribution> ToolbarItems { get; } = new();
    public ContributionList<TestStateContribution> TestStates { get; } = new();
    public ContributionList<TestCommandContribution> TestCommands { get; } = new();
    public ContributionList<ContextMenuContribution> ContextMenuItems { get; } = new();
    public ContributionList<SettingsPageContribution> SettingsPages { get; } = new();
    public ContributionList<SettingsSectionContribution> SettingsSections { get; } = new();
    // the preview pane's contract (w_31): what draws a file, the rows, blocks and buttons of its card
    public ContributionList<Features.Preview.PreviewRendererContribution> PreviewRenderers { get; } = new();
    public ContributionList<Features.Preview.PreviewInfoRowContribution> PreviewInfoRows { get; } = new();
    public ContributionList<Features.Preview.PreviewSectionContribution> PreviewSections { get; } = new();
    public ContributionList<Features.Preview.PreviewActionContribution> PreviewActions { get; } = new();

    /// <summary>Ids two features both asked for; the second was refused.</summary>
    public IEnumerable<string> RefusedIds => Commands.RefusedIds.Concat(SidebarSections.RefusedIds).Concat(Views.RefusedIds)
        .Concat(PaneOverrides.RefusedIds).Concat(StatusItems.RefusedIds).Concat(TopBars.RefusedIds).Concat(PaneTops.RefusedIds)
        .Concat(TestStates.RefusedIds).Concat(TestCommands.RefusedIds).Concat(SidebarFooters.RefusedIds).Concat(SidebarHeaders.RefusedIds)
        .Concat(ToolbarItems.RefusedIds).Concat(Overlays.RefusedIds).Concat(ContextMenuItems.RefusedIds).Concat(SettingsPages.RefusedIds).Concat(SettingsSections.RefusedIds)
        .Concat(PreviewRenderers.RefusedIds).Concat(PreviewInfoRows.RefusedIds).Concat(PreviewSections.RefusedIds).Concat(PreviewActions.RefusedIds);
}
