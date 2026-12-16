namespace SuperExplorer.App.Features.ContextMenu;

/// <summary>
/// Put in an element's <c>Tag</c> to say "a right-click here is about THIS item" for a place that has no <c>entry:</c> element of its
/// own (the gallery's big preview): the menu is the item's, and the selection is left as it is. Return null for "no item".
/// </summary>
internal sealed record ItemMenuTarget(Func<string?> Path);
