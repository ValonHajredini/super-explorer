using System.Runtime.InteropServices;
using SuperExplorer.Core;

namespace SuperExplorer.Shell;

/// <summary>
/// "This PC": asks the Windows Search index (the <c>SystemIndex</c> catalogue, through ADO and the Search.CollatorDSO provider — the
/// same question Explorer's search box asks) for names that contain the text. No package: ADO is late-bound COM. A PC with the
/// Windows Search service stopped answers with the reason, never with a crash. Blocking: call it off the UI thread.
/// </summary>
public static class WindowsSearchIndex
{
    private const string Connection = "Provider=Search.CollatorDSO;Extended Properties='Application=Windows';";

    /// <summary>The wildcards and the quote of the query language are text here.</summary>
    internal static string Pattern(string text) => text.Replace("'", "''");

    /// <summary>The text of a CONTAINS(): the quotes of the query language cannot be part of it.</summary>
    internal static string Phrase(string text) => Pattern(text.Replace("\"", " ")).Trim();

    internal static string Sql(string text, int top, bool contents = false) =>
        $"SELECT TOP {top} System.ItemPathDisplay, System.Size, System.DateModified, System.DateCreated, System.FileAttributes " +
        $"FROM SystemIndex WHERE System.FileName LIKE '%{Pattern(text)}%'" +
        (contents && Phrase(text).Length > 0 ? $" OR CONTAINS('\"{Phrase(text)}\"')" : "");

    /// <summary>
    /// The indexed items whose name matches (case, accents: <see cref="NameFolding"/>, applied again here because the index's
    /// LIKE is looser), at most <paramref name="max"/>. <paramref name="error"/> is a sentence when the index could not be asked.
    /// </summary>
    public static List<FileEntry> Query(string text, int max, bool showHidden, bool contents, CancellationToken cancel, out string? error)
    {
        error = null;
        var hits = new List<FileEntry>();
        var matcher = new NameMatcher(text);
        if (matcher.IsEmpty) return hits;
        dynamic? connection = null, rows = null;
        try
        {
            var adoConnection = Type.GetTypeFromProgID("ADODB.Connection");
            var adoRows = Type.GetTypeFromProgID("ADODB.Recordset");
            if (adoConnection == null || adoRows == null) throw new COMException("ADO is not installed.");
            connection = Activator.CreateInstance(adoConnection)!;
            connection.Open(Connection);
            rows = Activator.CreateInstance(adoRows)!;
            rows.Open(Sql(text, max * 2, contents), connection);
            while (!rows.EOF && hits.Count < max)
            {
                cancel.ThrowIfCancellationRequested();
                if (Read(rows, matcher, showHidden, contents) is { } entry) hits.Add(entry);
                rows.MoveNext();
            }
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception e) when (e is COMException or InvalidOperationException or Microsoft.CSharp.RuntimeBinder.RuntimeBinderException)
        {
            error = "Windows Search could not be asked. Is the Windows Search service running?";
        }
        finally
        {
            try { rows?.Close(); } catch (Exception) { }
            try { connection?.Close(); } catch (Exception) { }
        }
        return hits;
    }

    private static FileEntry? Read(dynamic row, NameMatcher matcher, bool showHidden, bool contents)
    {
        object? path = row.Fields["System.ItemPathDisplay"].Value;
        if (path is not string full || full.Length < 3 || full[1] != ':') return null; // not a file of a disk (an app, a mail)
        var normalized = PathUtil.Normalize(full);
        var name = PathUtil.Name(normalized);
        if (!contents && !matcher.Matches(name)) return null; // by text the index decided; by name its LIKE is looser than ours
        var attributes = row.Fields["System.FileAttributes"].Value is { } a ? (FileAttributes)Convert.ToInt32(a) : 0;
        var hidden = attributes.HasFlag(FileAttributes.Hidden) || attributes.HasFlag(FileAttributes.System);
        if (hidden && !showHidden) return null;
        var isDirectory = attributes.HasFlag(FileAttributes.Directory);
        object? size = row.Fields["System.Size"].Value;
        return new FileEntry
        {
            Path = normalized, Name = name, IsDirectory = isDirectory,
            IsHidden = attributes.HasFlag(FileAttributes.Hidden), IsSystem = attributes.HasFlag(FileAttributes.System),
            Link = !isDirectory && Kinds.ExtensionOf(name) == "lnk" ? LinkKind.Shortcut : LinkKind.None,
            Size = isDirectory || size == null ? null : Convert.ToInt64(size),
            Modified = Date(row.Fields["System.DateModified"].Value), Created = Date(row.Fields["System.DateCreated"].Value),
            Kind = ShellTypeNames.For(name, isDirectory),
        };
    }

    private static DateTime? Date(object? value) =>
        value is DateTime date ? DateTime.SpecifyKind(date, DateTimeKind.Utc) : null;
}
