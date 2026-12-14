using System.Windows;

namespace SuperExplorer.E2EKit;

/// <summary>One element of the app's UI Automation tree, as a test reads it. <see cref="Id"/> is the automation id — the test API.
/// <see cref="Bounds"/> are pixels from the window's top-left corner.</summary>
public sealed record UIElement(
    string Id, string Name, string ControlType, bool IsEnabled, bool IsSelected, bool? IsToggledOn, Rect Bounds, int Depth);

public static class UIElementListExtensions
{
    public static UIElement? WithId(this IEnumerable<UIElement> elements, string id) => elements.FirstOrDefault(e => e.Id == id);

    /// <summary>The name (the text, for a text block) of the element with this id; null when there is none.</summary>
    public static string? Text(this IEnumerable<UIElement> elements, string id) => elements.WithId(id)?.Name;

    /// <summary>Ids that start with <paramref name="prefix"/>, in tree order ("entry:" = the rows on screen, top to bottom).</summary>
    public static List<string> IdsWithPrefix(this IEnumerable<UIElement> elements, string prefix) =>
        elements.Where(e => e.Id.StartsWith(prefix, StringComparison.Ordinal)).Select(e => e.Id).ToList();

    /// <summary>The names of the rows on screen, top to bottom.</summary>
    public static List<string> EntryNames(this IEnumerable<UIElement> elements) =>
        elements.Where(e => e.Id.StartsWith("entry:", StringComparison.Ordinal)).Select(e => e.Name).ToList();
}
