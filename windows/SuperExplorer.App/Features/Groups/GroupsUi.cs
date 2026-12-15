using System.Runtime.CompilerServices;
using Microsoft.UI;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Groups;

/// <summary>What the groups' views share: colours, what a window was asked to open, the folder picker.</summary>
internal static class GroupsUi
{
    // Windows has no colour for the seven tag colours: these are the Fluent palette's
    public static Windows.UI.Color Color(GroupColor color) => color switch
    {
        GroupColor.Red => Windows.UI.Color.FromArgb(255, 232, 17, 35),
        GroupColor.Orange => Windows.UI.Color.FromArgb(255, 247, 99, 12),
        GroupColor.Yellow => Windows.UI.Color.FromArgb(255, 255, 185, 0),
        GroupColor.Green => Windows.UI.Color.FromArgb(255, 16, 124, 16),
        GroupColor.Blue => Windows.UI.Color.FromArgb(255, 0, 120, 212),
        GroupColor.Purple => Windows.UI.Color.FromArgb(255, 136, 23, 152),
        _ => Windows.UI.Color.FromArgb(255, 122, 117, 116),
    };

    public static Brush Brush(GroupColor color) => new SolidColorBrush(Color(color));

    private sealed class WindowState
    {
        public string? OpenRequest;
        public bool Rename;
        public string? OpenGroup;
    }

    private static readonly ConditionalWeakTable<WindowContext, WindowState> States = [];
    private static WindowState Of(WindowContext window) => States.GetOrCreateValue(window);

    /// <summary>Ask the window to open the group's flyout as soon as its tile is on screen (the sidebar click, a new group).</summary>
    public static void RequestOpen(WindowContext window, string groupId, bool rename = false)
    {
        var state = Of(window);
        state.OpenRequest = groupId;
        state.Rename = rename;
    }

    /// <summary>The group a tile should open now, once; null = none.</summary>
    public static (string Id, bool Rename)? TakeRequest(WindowContext window, IEnumerable<string> shown)
    {
        var state = Of(window);
        if (state.OpenRequest is not { } id || !shown.Contains(id)) return null;
        state.OpenRequest = null;
        return (id, state.Rename);
    }

    public static void SetOpen(WindowContext window, string? id) => Of(window).OpenGroup = id;
    public static string? OpenGroup(WindowContext window) => Of(window).OpenGroup;

    /// <summary>
    /// Asks the user for a folder (Add Folder): the system's picker, or under <c>SE_E2E=1</c> the file <c>e2e-groups-pick.json</c>
    /// (<c>{"path": …}</c>, taken once; none = cancelled).
    /// </summary>
    public static async Task<string?> PickFolderAsync(WindowContext window)
    {
        var services = window.Services;
        if (services.Environment.IsE2E)
        {
            var file = Path.Combine(services.Environment.UserData, "e2e-groups-pick.json");
            try
            {
                if (!File.Exists(file)) return null;
                using var document = System.Text.Json.JsonDocument.Parse(await File.ReadAllTextAsync(file));
                File.Delete(file);
                return document.RootElement.TryGetProperty("path", out var p) ? p.GetString() : null;
            }
            catch (Exception e) when (e is IOException or System.Text.Json.JsonException) { return null; }
        }
        if (window.Host is not { } host) return null;
        var picker = new Windows.Storage.Pickers.FolderPicker { SuggestedStartLocation = Windows.Storage.Pickers.PickerLocationId.Desktop };
        picker.FileTypeFilter.Add("*");
        WinRT.Interop.InitializeWithWindow.Initialize(picker, host.Handle);
        return (await picker.PickSingleFolderAsync())?.Path;
    }
}
