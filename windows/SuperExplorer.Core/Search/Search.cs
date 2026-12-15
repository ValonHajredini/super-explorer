using System.Collections.Concurrent;
using System.Threading.Channels;

namespace SuperExplorer.Core;

/// <summary>Where a search looks.</summary>
public enum SearchScope
{
    /// <summary>The pane's folder and every folder below it (the default).</summary>
    Subfolders,
    /// <summary>Only what is directly in the pane's folder.</summary>
    Folder,
    /// <summary>Everything the Windows Search index knows about (under test: a fixture the environment names).</summary>
    ThisPc,
}

/// <summary>What a pane is searching for. Non-null on a pane = the pane shows results instead of its folder.</summary>
public sealed record SearchSpec(string Text, SearchScope Scope = SearchScope.Subfolders, bool SkipHeavy = true);

/// <summary>One walk's question.</summary>
public sealed record SearchRequest(string Root, string Text, SearchScope Scope, bool SkipHeavy, bool ShowHidden)
{
    public int MaxResults { get; init; } = SearchEngine.DefaultMaxResults;
    /// <summary>The Type column's words for a name (the shell's); null = <see cref="Kinds.Fallback"/>.</summary>
    public Func<string, bool, string>? KindOf { get; init; }
    /// <summary>A per-entry test after the name matched (the seam for filters: kind, date, size, contents).</summary>
    public Func<FileEntry, bool>? Accepts { get; init; }
}

public enum SearchEventKind { Hits, Done }

/// <summary>A batch of results, or the end of the walk.</summary>
public sealed record SearchEvent(SearchEventKind Kind, IReadOnlyList<FileEntry> Hits, SearchSummary? Summary = null);

/// <param name="Truncated">The cap was reached: there are more results than were kept.</param>
/// <param name="FoldersScanned">Folders read.</param>
/// <param name="Unreadable">Folders Windows would not let the walk read (skipped without a word).</param>
/// <param name="Cancelled">The walk was stopped before it finished.</param>
public sealed record SearchSummary(bool Truncated, int FoldersScanned, int Unreadable, bool Cancelled, int Hits);

/// <summary>
/// "Search this folder and below": a walk with workers, level by level. Names are compared with <see cref="NameFolding"/>.
/// Junctions and symbolic links are never followed (a link to a folder can be a hit, never a place to walk into); hidden and
/// system items are left out unless the pane shows hidden files; the heavy folders of <see cref="HeavyFolders"/> are listed as
/// themselves but not entered while the switch is on. Hits arrive in batches of at most <see cref="BatchSize"/> or 50 ms, and
/// at most <see cref="DefaultMaxResults"/> are kept. Cancel the token and every worker stops at its next entry.
/// </summary>
public static class SearchEngine
{
    public const int DefaultMaxResults = 5_000;
    public const int BatchSize = 64;
    public const int Workers = 6;

    /// <summary>Folders full of what the user did not write (dependencies, build output, version control).</summary>
    public static readonly IReadOnlyList<string> HeavyFolders =
        ["node_modules", ".git", ".svn", ".hg", "bin", "obj", "build", "dist", ".next", ".vs", "__pycache__", ".gradle"];

    private static readonly HashSet<string> Heavy = new(HeavyFolders, StringComparer.OrdinalIgnoreCase);

    public static bool IsHeavy(string folderName) => Heavy.Contains(folderName);

    /// <summary>Runs the walk. The stream ends with one <see cref="SearchEventKind.Done"/>, also when cancelled.</summary>
    public static async IAsyncEnumerable<SearchEvent> Run(
        SearchRequest request, [System.Runtime.CompilerServices.EnumeratorCancellation] CancellationToken cancel = default)
    {
        var channel = Channel.CreateUnbounded<SearchEvent>(new UnboundedChannelOptions { SingleReader = true });
        var walk = Task.Run(() => Walk(request, channel.Writer, cancel), CancellationToken.None);
        await foreach (var item in channel.Reader.ReadAllAsync(CancellationToken.None)) yield return item;
        await walk;
    }

    private static void Walk(SearchRequest request, ChannelWriter<SearchEvent> output, CancellationToken cancel)
    {
        var matcher = new NameMatcher(request.Text);
        var hits = 0;
        var scanned = 0;
        var unreadable = 0;
        var truncated = false;
        var pending = new List<FileEntry>();
        var gate = new object();
        var clock = System.Diagnostics.Stopwatch.StartNew();
        long lastFlush = 0;
        using var stop = CancellationTokenSource.CreateLinkedTokenSource(cancel);

        void Flush()
        {
            // called with the gate held
            if (pending.Count == 0) return;
            output.TryWrite(new SearchEvent(SearchEventKind.Hits, pending));
            pending = [];
            lastFlush = clock.ElapsedMilliseconds;
        }

        void Add(FileEntry entry)
        {
            lock (gate)
            {
                if (hits >= request.MaxResults)
                {
                    truncated = true;
                    stop.Cancel();
                    return;
                }
                hits++;
                pending.Add(entry);
                if (pending.Count >= BatchSize || clock.ElapsedMilliseconds - lastFlush >= 50) Flush();
            }
        }

        try
        {
            if (!matcher.IsEmpty)
            {
                var level = new List<string> { request.Root };
                while (level.Count > 0 && !stop.IsCancellationRequested)
                {
                    var next = new ConcurrentBag<string>();
                    try
                    {
                        Parallel.ForEach(level, new ParallelOptions { MaxDegreeOfParallelism = Workers, CancellationToken = stop.Token }, folder =>
                        {
                            Interlocked.Increment(ref scanned);
                            if (!ScanFolder(folder, request, matcher, descend: request.Scope != SearchScope.Folder, next, Add, stop.Token))
                                Interlocked.Increment(ref unreadable);
                        });
                    }
                    catch (OperationCanceledException) { }
                    level = [.. next];
                }
            }
        }
        finally
        {
            lock (gate) Flush();
            output.TryWrite(new SearchEvent(SearchEventKind.Done, [],
                new SearchSummary(truncated, scanned, unreadable, cancel.IsCancellationRequested, hits)));
            output.Complete();
        }
    }

    /// <summary>Reads one folder. False when it could not be read.</summary>
    private static bool ScanFolder(
        string folder, SearchRequest request, NameMatcher matcher, bool descend, ConcurrentBag<string> next,
        Action<FileEntry> add, CancellationToken cancel)
    {
        var options = new EnumerationOptions
        {
            AttributesToSkip = 0, IgnoreInaccessible = true, RecurseSubdirectories = false, ReturnSpecialDirectories = false,
        };
        try
        {
            var all = new System.IO.Enumeration.FileSystemEnumerable<Found>(folder, (ref System.IO.Enumeration.FileSystemEntry e) => Found.From(ref e), options);
            foreach (var found in all)
            {
                cancel.ThrowIfCancellationRequested();
                var hidden = found.Attributes.HasFlag(FileAttributes.Hidden) || found.Attributes.HasFlag(FileAttributes.System);
                if (hidden && !request.ShowHidden) continue;
                var isLink = found.Attributes.HasFlag(FileAttributes.ReparsePoint) && found.IsDirectory;
                if (descend && found.IsDirectory && !isLink && !(request.SkipHeavy && IsHeavy(found.Name)))
                    next.Add(PathUtil.Combine(folder, found.Name));
                if (!matcher.Matches(found.Name)) continue;
                var entry = found.ToEntry(folder, request.KindOf);
                if (request.Accepts == null || request.Accepts(entry)) add(entry);
            }
            return true;
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
    }

    private readonly record struct Found(
        string Name, bool IsDirectory, FileAttributes Attributes, long Length, DateTime Modified, DateTime Created, bool IsShortcut)
    {
        public static Found From(ref System.IO.Enumeration.FileSystemEntry e) =>
            new(e.FileName.ToString(), e.IsDirectory, e.Attributes, e.IsDirectory ? 0 : e.Length,
                e.LastWriteTimeUtc.UtcDateTime, e.CreationTimeUtc.UtcDateTime, false);

        public FileEntry ToEntry(string folder, Func<string, bool, string>? kindOf)
        {
            var link = Attributes.HasFlag(FileAttributes.ReparsePoint) && IsDirectory ? LinkKind.Junction
                : !IsDirectory && Kinds.ExtensionOf(Name) == "lnk" ? LinkKind.Shortcut : LinkKind.None;
            return new FileEntry
            {
                Path = PathUtil.Combine(folder, Name),
                Name = Name,
                IsDirectory = IsDirectory,
                IsHidden = Attributes.HasFlag(FileAttributes.Hidden),
                IsSystem = Attributes.HasFlag(FileAttributes.System),
                Link = link,
                Size = IsDirectory ? null : Length,
                Modified = Modified.Year > 1700 ? Modified : null,
                Created = Created.Year > 1700 ? Created : null,
                Kind = kindOf?.Invoke(Name, IsDirectory) ?? Kinds.Fallback(Name, IsDirectory),
            };
        }
    }
}

/// <summary>The words and the places of a search's results: pure, so they are tested.</summary>
public static class SearchText
{
    /// <summary>
    /// The Folder column: where a hit lives. In a search below a folder it is the trail from that folder's name ("Projects\api");
    /// in "This PC" the whole path of the folder.
    /// </summary>
    public static string FolderOf(string root, string hitPath, SearchScope scope)
    {
        var parent = PathUtil.Parent(hitPath);
        if (scope == SearchScope.ThisPc || !PathUtil.IsInside(parent, root) && !PathUtil.Same(parent, root)) return parent;
        var rootName = PathUtil.IsRoot(root) ? root.TrimEnd('\\') : PathUtil.Name(root);
        if (PathUtil.Same(parent, root)) return rootName;
        var relative = parent[root.Length..].TrimStart('\\');
        return rootName + "\\" + relative;
    }

    public static string ScopeTitle(SearchScope scope) => scope switch
    {
        SearchScope.Folder => "This folder only",
        SearchScope.ThisPc => "This PC",
        _ => "This folder and below",
    };

    /// <summary>The line under a search: how many, where, what was cut.</summary>
    public static string Status(int count, bool running, bool truncated, SearchScope scope, string rootName)
    {
        if (running) return count == 0 ? "Searching…" : $"Searching… {count:N0} found";
        var where = scope switch
        {
            SearchScope.Folder => $" in {rootName}",
            SearchScope.ThisPc => " on this PC",
            _ => $" in {rootName} and below",
        };
        var results = count == 1 ? "1 result" : $"{count:N0} results";
        return truncated ? $"Showing the first {count:N0} results{where}. Narrow the search to see the rest." : results + where;
    }
}
