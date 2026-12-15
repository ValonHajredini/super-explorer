using Microsoft.UI.Xaml;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Preview;

// The preview pane's contribution points (the renderer contract every preview task plugs into). They live on the AppRegistry:
// PreviewRenderers, PreviewInfoRows, PreviewSections, PreviewActions. See "The preview pane (w_31)" in windows\README.md.

/// <summary>What a renderer is made for.</summary>
public sealed record PreviewRendererContext(WindowContext Window, FileEntry Entry);

/// <summary>
/// What fills the area above the title for ONE file. The pane makes it when the file is selected and <see cref="Dispose"/>s it the
/// moment the selection moves on (or the pane goes away): nothing may keep running for a file nobody looks at. Start loading in the
/// constructor or when <see cref="Element"/> loads, off the UI thread, and cancel the work in <see cref="IDisposable.Dispose"/>.
/// </summary>
public interface IPreviewRenderer : IDisposable
{
    /// <summary>
    /// What is drawn. The pane gives it exactly the room it has (its own wishes — a long line, a wide table — are ignored and what it
    /// draws is clipped), so it can never widen the pane. Read well from 240 pixels up: wrap, or scroll inside.
    /// </summary>
    FrameworkElement Element { get; }

    /// <summary>
    /// The same file changed on disk (a new size or modification date; never called otherwise): refresh in place, keep zoom and
    /// scroll, and answer true. False = "replace me with a fresh one".
    /// </summary>
    bool Update(FileEntry entry);

    /// <summary>What this renderer adds to the driver's <c>features.preview.rendererState</c>: anything JSON can hold.</summary>
    object? TestState => null;
}

/// <summary>A renderer whose picture zooms: View ▸ Zoom in / out / Fit / Actual size act on it.</summary>
public interface IPreviewZoomable
{
    void ZoomIn();
    void ZoomOut();
    void ZoomToFit();
    void ActualSize();
}

/// <summary>A renderer whose picture turns: View ▸ Rotate view (a quarter turn of the VIEW, never of the file).</summary>
public interface IPreviewRotatable
{
    void Rotate();
}

/// <summary>
/// Draws a single file in the pane. <see cref="Match"/> scores the entry (image 20; 0 = not mine; the pane's own info card is the
/// fallback when nobody claims it); the highest score wins, the earlier <see cref="Order"/> on a tie. <see cref="Match"/> runs on
/// the UI thread at every selection change: decide from the entry alone (extension, size) — never open or stat the file there.
/// </summary>
public sealed record PreviewRendererContribution(
    string Id, int Order, Func<FileEntry, int> Match, Func<PreviewRendererContext, IPreviewRenderer> Make) : IContribution;

/// <summary>What a row of the info list says.</summary>
public abstract record PreviewRowValue
{
    public sealed record Text(string Value) : PreviewRowValue;
    /// <summary>A folder, shown as a link that goes there in the active pane (with <see cref="Select"/> selected when given).</summary>
    public sealed record FolderLink(string Folder, string? Select = null) : PreviewRowValue;
}

/// <summary>
/// A row of the list under the title ("Created", "Where"…). Rows with the same <see cref="Label"/> collapse to the highest
/// <see cref="Priority"/> that has a value, so a feature replaces a placeholder row without registration-order games. A value that
/// arrives later: call <see cref="PreviewHub.InvalidateRows"/>.
/// </summary>
public sealed record PreviewInfoRowContribution(
    string Id, int Order, string Label, int Priority, Func<FileEntry, PreviewRowValue?> Value) : IContribution;

/// <summary>A block under the rows and above the buttons for the entry the pane describes.</summary>
public sealed record PreviewSectionContribution(
    string Id, int Order, Func<FileEntry, bool>? When, Func<WindowContext, FileEntry, FrameworkElement> Create) : IContribution;

public enum PreviewActionPlacement
{
    /// <summary>The bar under the pane: Open, Open with, More…. A 300-pixel pane holds three.</summary>
    Button,
    /// <summary>A line of the More… menu.</summary>
    More,
    /// <summary>A small icon button at the right of the title, never over the content.</summary>
    Header,
}

/// <summary>What an action acts on: the previewed selection (empty = the folder the pane shows).</summary>
public sealed record PreviewActionContext(WindowContext Window, PaneId Pane, IReadOnlyList<FileEntry> Selection, FileEntry? Subject)
{
    public IReadOnlyList<string> Paths => Selection.Count > 0 ? Selection.Select(e => e.Path).ToList() : Subject == null ? [] : [Subject.Path];
}

public sealed record PreviewActionContribution(
    string Id, int Order, PreviewActionPlacement Placement, string Title, Func<PreviewActionContext, Task> Run) : IContribution
{
    /// <summary>A Segoe Fluent Icons character for a header button.</summary>
    public string? Glyph { get; init; }
    /// <summary>Null = always offered (and enabled).</summary>
    public Func<PreviewActionContext, bool>? When { get; init; }
}

/// <summary>Tells the pane that something it shows for the current item changed without the file changing (a size measured, tags read).</summary>
public static class PreviewHub
{
    public static event Action? RowsChanged;

    /// <summary>Any thread. The pane builds its rows again on the UI thread.</summary>
    public static void InvalidateRows() => RowsChanged?.Invoke();
}
