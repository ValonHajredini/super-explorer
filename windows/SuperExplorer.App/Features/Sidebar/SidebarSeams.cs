using SuperExplorer.App.Services;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.Sidebar;

/// <summary>
/// Where the sidebar reads the user's Windows. Under <c>SE_E2E=1</c> none of it is read: fixtures stand in, and without one there
/// is nothing (<c>SE_QUICK_ACCESS</c>: a file with one folder per line; <c>SE_NETWORK_SHORTCUTS_DIR</c>; <c>SE_CLOUD_DIRS</c>:
/// folders separated by <c>;</c>). A release build has removed every <c>SE_*</c> variable before this runs.
/// </summary>
internal static class SidebarSeams
{
    private static string? Variable(string name) =>
        Environment.GetEnvironmentVariable(name) is { Length: > 0 } value ? value : null;

    public static async Task<IReadOnlyList<string>> QuickAccessAsync(AppServices services)
    {
        if (!services.Environment.IsE2E) return await SidebarSources.QuickAccessPinsAsync();
        return Variable("SE_QUICK_ACCESS") is { } file
            ? (SettingsText.Read(file) ?? "").Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            : [];
    }

    public static IReadOnlyList<Place> NetworkLocations(AppServices services)
    {
        if (!services.Environment.IsE2E) return SidebarSources.NetworkLocations();
        return Variable("SE_NETWORK_SHORTCUTS_DIR") is { } folder ? SidebarSources.NetworkLocations(folder) : [];
    }

    public static IReadOnlyList<Place> CloudFolders(AppServices services)
    {
        if (!services.Environment.IsE2E) return SidebarSources.CloudFolders();
        return Variable("SE_CLOUD_DIRS") is { } folders ? SidebarSources.Folders(folders.Split(';')) : [];
    }
}
