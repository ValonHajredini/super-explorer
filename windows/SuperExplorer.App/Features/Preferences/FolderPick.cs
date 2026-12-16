using SuperExplorer.App.Features.Settings;
using SuperExplorer.App.Services;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Preferences;

/// <summary>Asks the user for a folder: the system's folder picker, or under <c>SE_E2E=1</c> the file <c>e2e-settings-pick.json</c> (<c>{"path": …}</c>; none = cancelled).</summary>
internal static class FolderPick
{
    public static async Task<string?> AskAsync(AppServices services)
    {
        if (services.Environment.IsE2E)
        {
            var file = Path.Combine(services.Environment.UserData, "e2e-settings-pick.json");
            try
            {
                if (!File.Exists(file)) return null;
                using var document = System.Text.Json.JsonDocument.Parse(await File.ReadAllTextAsync(file));
                return document.RootElement.TryGetProperty("path", out var p) ? p.GetString() : null;
            }
            catch (Exception e) when (e is IOException or System.Text.Json.JsonException) { return null; }
        }
        var picker = new Windows.Storage.Pickers.FolderPicker { SuggestedStartLocation = Windows.Storage.Pickers.PickerLocationId.Desktop };
        picker.FileTypeFilter.Add("*");
        WinRT.Interop.InitializeWithWindow.Initialize(picker, SettingsWindowHost.Handle);
        var folder = await picker.PickSingleFolderAsync();
        return folder?.Path;
    }
}
