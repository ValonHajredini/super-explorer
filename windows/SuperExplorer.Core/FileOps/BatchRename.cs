using System.Globalization;

namespace SuperExplorer.Core;

public enum BatchMode { Replace, Add, Format }
/// <summary>Index: Photo 1, Photo 2 · Counter: Photo 01, Photo 02 · Date: Photo 2026-12-11 08.49.00.</summary>
public enum BatchFormat { Index, Counter, Date }
public enum BatchPosition { After, Before }

/// <summary>What the rename sheet has been told.</summary>
public sealed record BatchSettings
{
    public BatchMode Mode { get; init; } = BatchMode.Replace;
    /// <summary>Replace text: every occurrence of this (case-sensitive) …</summary>
    public string Find { get; init; } = "";
    /// <summary>… becomes this.</summary>
    public string ReplaceWith { get; init; } = "";
    /// <summary>Add text: this goes before or after the base name.</summary>
    public string AddText { get; init; } = "";
    public BatchPosition AddPosition { get; init; } = BatchPosition.After;
    /// <summary>Format: the numbering style, the name it numbers, the first number (as typed) and its place.</summary>
    public BatchFormat Format { get; init; } = BatchFormat.Index;
    public string CustomName { get; init; } = "";
    public string Start { get; init; } = "1";
    public BatchPosition FormatPosition { get; init; } = BatchPosition.After;
}

/// <summary>What the rules need to know about each selected item.</summary>
public sealed record BatchSource(string Path, bool IsFolder, DateTime Modified)
{
    public string Name => PathUtil.Name(Path);
    public string Folder => PathUtil.Parent(Path);
}

public enum BatchProblemKind { Invalid, Duplicate, Taken }

public sealed record BatchProblem(BatchProblemKind Kind, NameProblem? Name = null)
{
    /// <summary>The words beside the row.</summary>
    public string Message => Kind switch
    {
        BatchProblemKind.Invalid => Name switch
        {
            NameProblem.Empty => "The name can’t be empty.",
            NameProblem.ForbiddenCharacter => "A name can’t contain any of \\ / : * ? \" < > |",
            NameProblem.TooLong => "The name is too long.",
            NameProblem.TrailingDotOrSpace => "A name can’t end with a dot or a space.",
            NameProblem.Reserved => "Windows keeps this name for a device.",
            _ => "This name can’t be used.",
        },
        BatchProblemKind.Duplicate => "Another item would get the same name.",
        _ => "An item with that name already exists.",
    };

    public string Id => Kind.ToString().ToLowerInvariant();
}

public sealed record BatchPreview(string Path, string OldName, string NewName, BatchProblem? Problem)
{
    /// <summary>An item whose name stays is left out of the rename.</summary>
    public bool Changed => !string.Equals(NewName, OldName, StringComparison.Ordinal);
}

public sealed record BatchSummary(int Changes, int Conflicts)
{
    /// <summary>Rename may be pressed: something changes and nothing is wrong.</summary>
    public bool CanRename => Changes > 0 && Conflicts == 0;
}

/// <summary>
/// The rules of "rename several items" (Mac I2, Hap's E2.7), as pure functions: what each item would be called, and which of the
/// new names cannot be used. Replace text, Add text, Format (a numbered series). Every mode works on the base name: the extension
/// (<c>.jpg</c>, <c>.tar.gz</c>) always stays, and a folder's whole name is its base. No file system and no UI.
/// </summary>
public static class BatchRename
{
    /// <summary>The first number of a Format rename: a whole number from 0 up; blank or nonsense is 1.</summary>
    public static int StartNumber(string text) =>
        int.TryParse(text.Trim(), NumberStyles.None, CultureInfo.InvariantCulture, out var n) ? Math.Min(n, 1_000_000_000) : 1;

    /// <summary>"2026-12-11 08.49.00": local time, no characters a file name can't have.</summary>
    public static string DateLabel(DateTime modified) => modified.ToLocalTime().ToString("yyyy-MM-dd HH.mm.ss", CultureInfo.InvariantCulture);

    private static List<(string Base, string Ext)> Parts(IReadOnlyList<BatchSource> sources, BatchSettings settings)
    {
        var first = StartNumber(settings.Start);
        var width = Math.Max(2, (first + Math.Max(0, sources.Count - 1)).ToString(CultureInfo.InvariantCulture).Length);
        var result = new List<(string, string)>();
        for (var i = 0; i < sources.Count; i++)
        {
            var (stem, ext) = FileOpNames.Split(sources[i].Name, sources[i].IsFolder);
            switch (settings.Mode)
            {
                case BatchMode.Replace:
                    // typed text and names may differ in Unicode form ("ü" or "u" + "¨"): compare composed, character by character
                    var find = settings.Find.Normalize(System.Text.NormalizationForm.FormC);
                    result.Add((find.Length == 0 ? stem
                        : stem.Normalize(System.Text.NormalizationForm.FormC).Replace(find, settings.ReplaceWith, StringComparison.Ordinal), ext));
                    break;
                case BatchMode.Add:
                    result.Add((settings.AddPosition == BatchPosition.Before ? settings.AddText + stem : stem + settings.AddText, ext));
                    break;
                default:
                    var number = first + i;
                    var label = settings.Format switch
                    {
                        BatchFormat.Index => number.ToString(CultureInfo.InvariantCulture),
                        BatchFormat.Counter => number.ToString(CultureInfo.InvariantCulture).PadLeft(width, '0'),
                        _ => DateLabel(sources[i].Modified),
                    };
                    var words = settings.FormatPosition == BatchPosition.Before ? new[] { label, settings.CustomName } : [settings.CustomName, label];
                    result.Add((string.Join(' ', words.Where(w => w.Length > 0)), ext));
                    break;
            }
        }
        return result;
    }

    public static IReadOnlyList<string> NewNames(IReadOnlyList<BatchSource> sources, BatchSettings settings) =>
        Parts(sources, settings).Select(p => p.Base + p.Ext).ToList();

    private static string Key(string folder, string name) => PathUtil.Normalize(PathUtil.Combine(folder, name)).ToUpperInvariant();

    /// <summary>
    /// What every item would be called, and what is wrong with it. <paramref name="existing"/> lists, per folder, every name found in
    /// it (hidden items too). The names the batch's own items have now do not count: they are about to be free (or renamed again).
    /// </summary>
    public static IReadOnlyList<BatchPreview> Preview(IReadOnlyList<BatchSource> sources, BatchSettings settings,
        IReadOnlyDictionary<string, IReadOnlyList<string>> existing)
    {
        var parts = Parts(sources, settings);
        var own = new HashSet<string>(sources.Select(s => Key(s.Folder, s.Name)));
        // what is NOT part of the batch, built once: a preview of a thousand items is one pass
        var others = new HashSet<string>();
        foreach (var (folder, names) in existing)
            foreach (var name in names)
            {
                var key = Key(folder, name);
                if (!own.Contains(key)) others.Add(key);
            }
        var uses = new Dictionary<string, int>();
        for (var i = 0; i < sources.Count; i++)
        {
            var key = Key(sources[i].Folder, parts[i].Base + parts[i].Ext);
            uses[key] = uses.GetValueOrDefault(key) + 1;
        }

        var previews = new List<BatchPreview>();
        for (var i = 0; i < sources.Count; i++)
        {
            var name = parts[i].Base + parts[i].Ext;
            var preview = new BatchPreview(sources[i].Path, sources[i].Name, name, null);
            var key = Key(sources[i].Folder, name);
            BatchProblem? problem = null;
            if (preview.Changed && string.IsNullOrWhiteSpace(parts[i].Base)) problem = new(BatchProblemKind.Invalid, NameProblem.Empty);
            else if (preview.Changed && FileNaming.Problem(name) is { } invalid) problem = new(BatchProblemKind.Invalid, invalid);
            else if (uses.GetValueOrDefault(key) > 1) problem = new(BatchProblemKind.Duplicate);
            else if (preview.Changed && others.Contains(key)) problem = new(BatchProblemKind.Taken);
            previews.Add(preview with { Problem = problem });
        }
        return previews;
    }

    public static BatchSummary Summary(IReadOnlyList<BatchPreview> previews) =>
        new(previews.Count(p => p.Changed), previews.Count(p => p.Problem != null));

    /// <summary>Only the items whose name changes.</summary>
    public static IReadOnlyList<RenamePair> Pairs(IReadOnlyList<BatchPreview> previews) =>
        previews.Where(p => p.Changed).Select(p => new RenamePair(p.Path, PathUtil.Combine(PathUtil.Parent(p.Path), p.NewName))).ToList();

    /// <summary>May these items be renamed together? Not when one of them holds another.</summary>
    public static bool CanRenameTogether(IEnumerable<string> paths)
    {
        var all = paths.Select(PathUtil.Normalize).ToList();
        var set = new HashSet<string>(all, PathUtil.Comparer);
        foreach (var path in all)
            for (var parent = PathUtil.Parent(path); !PathUtil.IsRoot(parent); parent = PathUtil.Parent(parent))
                if (set.Contains(parent)) return false;
        return true;
    }
}

/// <summary>One rename of a batch: <see cref="From"/> becomes <see cref="To"/>, in the same folder.</summary>
public sealed record RenamePair(string From, string To);
