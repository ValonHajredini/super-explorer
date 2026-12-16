using SuperExplorer.App.Services;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Preview;

/// <summary>The pane's wish (Alt+P) and its width: one for every window and tab, remembered in <c>settings\preview.json</c>. UI thread.</summary>
internal static class PreviewStore
{
    private static PreviewSettings? settings;
    private static string PathOf(AppServices services) => SettingsText.PathFor(services.Environment.UserData, "preview");

    public static event Action? Changed;

    public static PreviewSettings Get(AppServices services) => settings ??= PreviewSettings.FromJson(SettingsText.Read(PathOf(services)));

    public static void Set(AppServices services, PreviewSettings next)
    {
        if (next == Get(services)) return;
        settings = next;
        SettingsText.Write(PathOf(services), next.ToJson());
        Changed?.Invoke();
    }
}
