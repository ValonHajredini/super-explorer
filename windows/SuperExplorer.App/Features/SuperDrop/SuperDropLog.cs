using System.Text.RegularExpressions;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>
/// A small plain log of what Super Drop did, for the person who must say why two computers do not meet: <c>&lt;user data&gt;\superdrop.log</c>
/// (by default <c>%LocalAppData%\Super Explorer\superdrop.log</c>), written in every build, never more than 1 MB (when it is full it starts again).
/// Time, short IDs, the step and the kind of an error. <b>Never</b> a file name or a path (a path in an engine line becomes "&lt;path&gt;"), a name of a computer,
/// an address, a key, a nonce, a ticket or a password.
/// </summary>
public sealed partial class SuperDropLog(string? path)
{
    public const long MaxBytes = 1_000_000;
    private readonly object gate = new();
    private int engineLinesWritten;
    private string? lastEngineLine;

    public string? Path => path;

    public void Write(string step, string? shortId = null, string? detail = null)
    {
        if (path is null) return;
        var line = DateTimeOffset.Now.ToString("yyyy-MM-dd HH:mm:ss.fff") + " " + step + (shortId is null ? "" : " [" + shortId + "]") + (detail is null ? "" : " " + Clean(detail));
        lock (gate)
        {
            try
            {
                Directory.CreateDirectory(System.IO.Path.GetDirectoryName(path)!);
                if (File.Exists(path) && new FileInfo(path).Length > MaxBytes) File.Delete(path);
                File.AppendAllText(path, line + "\n");
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }

    /// <summary>The engine keeps its last 500 lines in memory: the ones not written yet are written (cleaned).</summary>
    public void Engine(IReadOnlyList<string> lines)
    {
        if (path is null || lines.Count == 0) return;
        int from;
        lock (gate)
        {
            var at = lastEngineLine is null ? -1 : lines.ToList().LastIndexOf(lastEngineLine);
            from = at < 0 ? (engineLinesWritten == 0 ? 0 : Math.Max(0, lines.Count - 25)) : at + 1;
            lastEngineLine = lines[^1];
            engineLinesWritten += lines.Count - from;
        }
        for (var i = from; i < lines.Count; i++) Write("engine", null, lines[i]);
    }

    /// <summary>One line, no path, no address, no long text.</summary>
    public static string Clean(string text)
    {
        text = PathPattern().Replace(text, "<path>");
        text = AddressPattern().Replace(text, "<address>");
        text = text.Replace('\r', ' ').Replace('\n', ' ');
        return text.Length > 200 ? text[..200] + "…" : text;
    }

    [GeneratedRegex(@"(?:[A-Za-z]:[\\/]|\\\\)[^\s""']*")] private static partial Regex PathPattern();
    [GeneratedRegex(@"\b\d{1,3}(?:\.\d{1,3}){3}(?::\d+)?\b|\[[0-9a-fA-F:]+\](?::\d+)?")] private static partial Regex AddressPattern();
}
