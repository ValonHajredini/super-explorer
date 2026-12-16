namespace SuperExplorer.Core;

/// <summary>Where the picture in the peek window comes from (Mac Q1 has the system's panel; Windows has no Quick Look, so the app brings its own).</summary>
public enum PeekSource
{
    /// <summary>A preview-pane renderer (image, text, PDF, page, sheet, media, archive).</summary>
    Renderer,
    /// <summary>The preview handler Windows has for the type (<c>IPreviewHandler</c>: Office and other installed types).</summary>
    ShellHandler,
    /// <summary>The info card: the shell thumbnail or the large icon, the name and the facts.</summary>
    Card,
}

/// <summary>What the peek window does. Pure, unit-tested; the window only shows the result (Mac Q1's rules, ported).</summary>
public static class PeekRules
{
    /// <summary>The key the preview handler registry entry lives under (<c>shellex\{this}</c>), the same one Explorer's preview pane reads.</summary>
    public const string HandlerInterface = "{8895b1c6-b41f-4c1c-a562-0d564250836f}";

    /// <summary>The window is this part of the area it floats over, never smaller than the minimum and never bigger than the area.</summary>
    public const double AreaShare = 0.8;
    public const double MinimumWidth = 420;
    public const double MinimumHeight = 300;

    /// <summary>
    /// Does Space open peek? Not while a word is being typed (the Space is part of the name), never while a text box is edited,
    /// and only while the keyboard is in the file view (a toolbar or the sidebar keeps its own Space).
    /// </summary>
    public static bool SpaceOpens(bool wordBeingTyped, bool textBeingEdited, bool keyboardInFileView) =>
        !wordBeingTyped && !textBeingEdited && keyboardInFileView;

    /// <summary>Esc closes peek while it is open and no text box is being edited; Space closes it under the same rules as it opens.</summary>
    public static bool EscapeCloses(bool open, bool textBeingEdited) => open && !textBeingEdited;

    // What the window shows: nothing selected = the folder the pane shows; one item = that item; several = the first (the title says how many).

    /// <summary>"notes.txt", or "notes.txt (1 of 3 selected)" — the window's title.</summary>
    public static string Title(string name, int selected) => selected > 1 ? $"{name} (+{selected - 1} more selected)" : name;

    /// <summary>The window's size, in device-independent pixels, inside an area of this size (centred by the caller).</summary>
    public static (double Width, double Height) Size(double areaWidth, double areaHeight)
    {
        var width = Math.Max(MinimumWidth, areaWidth * AreaShare);
        var height = Math.Max(MinimumHeight, areaHeight * AreaShare);
        return (Math.Min(width, Math.Max(0, areaWidth)), Math.Min(height, Math.Max(0, areaHeight)));
    }

    /// <summary>
    /// Which source draws the file: a renderer that claims it wins (its score is above 0), else Windows' own preview handler, else
    /// the card. Folders and files with no content (empty) never go to a handler.
    /// </summary>
    public static PeekSource Choose(int rendererScore, bool hasHandler) =>
        rendererScore > 0 ? PeekSource.Renderer : hasHandler ? PeekSource.ShellHandler : PeekSource.Card;

    /// <summary>
    /// The registry keys (under <c>HKEY_CLASSES_ROOT</c>) that may name the preview handler of a file, most specific first:
    /// the extension itself, its ProgID (<paramref name="progId"/>, the extension key's default value), then the system's
    /// per-extension and per-perceived-type associations. Each ends in <c>shellex\{8895b1c6-…}</c>; its default value is a CLSID.
    /// </summary>
    public static IReadOnlyList<string> HandlerKeys(string? extension, string? progId, string? perceivedType)
    {
        var ext = Normalise(extension);
        if (ext.Length == 0) return [];
        var keys = new List<string> { $@"{ext}\shellex\{HandlerInterface}" };
        if (!string.IsNullOrWhiteSpace(progId)) keys.Add($@"{progId}\shellex\{HandlerInterface}");
        keys.Add($@"SystemFileAssociations\{ext}\shellex\{HandlerInterface}");
        if (!string.IsNullOrWhiteSpace(perceivedType)) keys.Add($@"SystemFileAssociations\{perceivedType}\shellex\{HandlerInterface}");
        return keys;
    }

    /// <summary>A CLSID read from the registry in the form {xxxxxxxx-…}; null when it is not one.</summary>
    public static Guid? ParseClsid(string? value) =>
        value != null && value.Trim() is { Length: 38 } text && text[0] == '{' && Guid.TryParse(text, out var guid) ? guid : null;

    /// <summary>Extensions Windows previews with the handler of the program that runs them: never asked, a program must not run to be looked at.</summary>
    public static bool NeverUsesHandler(string? extension) =>
        Normalise(extension) is ".exe" or ".dll" or ".sys" or ".scr" or ".msi" or ".com" or ".lnk" or ".url" or "";

    private static string Normalise(string? extension)
    {
        if (string.IsNullOrWhiteSpace(extension)) return "";
        var trimmed = extension.Trim().ToLowerInvariant();
        return trimmed.StartsWith('.') ? trimmed : "." + trimmed;
    }
}
