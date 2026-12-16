using SuperExplorer.App.Services;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.StatusBar;

/// <summary>One choice for every window and tab, remembered. UI thread.</summary>
internal static class StatusBarVisibility
{
    private static StatusBarSettings? settings;
    private static string PathOf(AppServices services) => SettingsText.PathFor(services.Environment.UserData, "status-bar");

    public static event Action? Changed;

    public static bool IsHidden(AppServices services) =>
        (settings ??= StatusBarSettings.FromJson(SettingsText.Read(PathOf(services)))).Hidden;

    public static void Toggle(AppServices services)
    {
        settings = new StatusBarSettings(!IsHidden(services));
        SettingsText.Write(PathOf(services), settings.ToJson());
        Changed?.Invoke();
    }
}
