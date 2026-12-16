namespace SuperExplorer.Core;

public sealed partial class BrowserModel : IDisposable
{
    /// <summary>The tab is gone: every pane lets go of its folder (and of the folder's watch) and lists nothing any more.</summary>
    public void Dispose()
    {
        foreach (var pane in entries.Values) pane.Dispose();
        scrollSavers.Clear();
    }
}
