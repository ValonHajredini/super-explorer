using SuperExplorer.App.Services;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.TextPreview;

/// <summary>Rendered or Source for every Markdown file: one choice for every window, remembered in <c>settings\previewtext.json</c>. UI thread.</summary>
internal static class TextStore
{
    private static PreviewTextSettings? settings;
    private static string PathOf(AppServices services) => SettingsText.PathFor(services.Environment.UserData, "previewtext");

    public static event Action? Changed;

    public static PreviewTextSettings Get(AppServices services) => settings ??= PreviewTextSettings.FromJson(SettingsText.Read(PathOf(services)));

    public static void Set(AppServices services, PreviewTextSettings next)
    {
        if (next == Get(services)) return;
        settings = next;
        SettingsText.Write(PathOf(services), next.ToJson());
        Changed?.Invoke();
    }
}
