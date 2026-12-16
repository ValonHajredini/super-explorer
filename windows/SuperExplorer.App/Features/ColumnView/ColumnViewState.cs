using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.ColumnView;

/// <summary>The column widths, one set for the app, remembered in <c>settings\column-view.json</c>. UI thread only.</summary>
internal static class ColumnViewState
{
    private static ColumnWidths? widths;
    private static Task saving = Task.CompletedTask;
    /// <summary>How often the widths were written (the driver's <c>state</c>).</summary>
    public static int Saved { get; private set; }

    public static ColumnWidths Widths(WindowContext window) => widths ??= ColumnWidths.FromJson(
        SettingsFile.Read(SettingsFile.PathFor(window.Services.Environment.UserData, "column-view")));

    public static void Record(WindowContext window, IReadOnlyList<double> shown)
    {
        var next = Widths(window).Record(shown);
        if (next.Equals(widths)) return;
        widths = next;
        var path = SettingsFile.PathFor(window.Services.Environment.UserData, "column-view");
        var json = next.ToJson();
        Saved++;
        saving = saving.ContinueWith(_ => SettingsFile.Write(path, json), TaskScheduler.Default);
    }
}
