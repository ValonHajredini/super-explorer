using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace SuperExplorer.Core;

public enum PathKind { Missing, File, Folder }

/// <summary>One path as the command line named it. <see cref="Select"/>: Explorer's <c>/select,&lt;path&gt;</c> — show the item in its folder.</summary>
public sealed record OpenRequest(string Path, bool Select = false);

/// <summary>What to open: <see cref="Folder"/> in a tab, with <see cref="SelectItem"/> selected in it when there is one.</summary>
public sealed record OpenTarget(string Folder, string? SelectItem = null);

/// <summary>
/// Folders and files handed to the app from outside (the command line, a second launch, Explorer's <c>/select,</c>): what they mean and
/// what is opened. Pure: the disk is asked through the probe. The Mac's R1 rules, with Windows' spellings.
/// </summary>
public static class OpenPaths
{
    /// <summary>At most this many tabs for one hand-over.</summary>
    public const int MaxOpen = 30;
    /// <summary>At most this many paths are looked at (the disk is asked for each).</summary>
    public const int MaxProbed = 200;

    /// <summary>
    /// The paths in a command line. Understood: a plain path (relative ones from <paramref name="workingFolder"/>), a
    /// <c>file:</c> URL, <c>/select,&lt;path&gt;</c> (the path in the same argument or the next one), and Explorer's <c>/e,&lt;path&gt;</c> /
    /// <c>/root,&lt;path&gt;</c>. Other switches, our own <c>--</c> options and empty arguments are skipped.
    /// </summary>
    public static IReadOnlyList<OpenRequest> ParseArguments(IReadOnlyList<string> args, string workingFolder)
    {
        var requests = new List<OpenRequest>();
        for (var i = 0; i < args.Count; i++)
        {
            var arg = (args[i] ?? "").TrimStart();
            if (string.IsNullOrWhiteSpace(arg) || arg.StartsWith("--", StringComparison.Ordinal)) continue;
            var select = false;
            if (arg.Length > 0 && arg[0] == '/')
            {
                var comma = arg.IndexOf(',');
                var name = (comma < 0 ? arg : arg[..comma]).ToLowerInvariant();
                if (name is not ("/select" or "/e" or "/root")) continue; // /n, /separate, /idlist…: not a path
                select = name == "/select";
                var rest = comma < 0 ? "" : arg[(comma + 1)..].TrimStart();
                if (rest.Length == 0 && select && i + 1 < args.Count) rest = (args[++i] ?? "").TrimStart(); // "/select," "C:\a b\c.txt"
                arg = rest;
                if (arg.Length == 0) continue;
            }
            if (Resolve(arg, workingFolder) is { } path) requests.Add(new OpenRequest(path, select));
        }
        return requests;
    }

    private static string? Resolve(string text, string workingFolder)
    {
        text = text.TrimStart().Trim('"'); // a trailing space is part of the name, not padding
        if (string.IsNullOrWhiteSpace(text)) return null;
        if (text.StartsWith("file:", StringComparison.OrdinalIgnoreCase))
        {
            if (!Uri.TryCreate(text, UriKind.Absolute, out var uri) || !uri.IsFile) return null;
            text = uri.LocalPath;
        }
        else if (text.Contains("://", StringComparison.Ordinal)) return null; // another kind of address
        if (text.IndexOfAny(['\0', '<', '>', '|', '"', '*', '?']) >= 0) return null;
        try
        {
            if (!Path.IsPathFullyQualified(text))
            {
                if (string.IsNullOrWhiteSpace(workingFolder) || !Path.IsPathFullyQualified(workingFolder)) return null;
                text = Path.GetFullPath(text, workingFolder);
            }
        }
        catch (ArgumentException) { return null; }
        return PathUtil.Normalize(text);
    }

    /// <summary>
    /// Folders open themselves; a file opens its folder with the file selected; <c>/select,</c> of a folder opens its parent with
    /// the folder selected (Explorer's way). A path that is not there is skipped. A folder named twice is one tab (it takes the
    /// selection of whichever request had one). At most <see cref="MaxProbed"/> paths are asked about and <see cref="MaxOpen"/> opened.
    /// </summary>
    public static IReadOnlyList<OpenTarget> Classify(IEnumerable<OpenRequest> requests, Func<string, PathKind> probe)
    {
        var targets = new List<OpenTarget>();
        var seen = new Dictionary<string, int>(PathUtil.Comparer);
        foreach (var request in requests.Take(MaxProbed))
        {
            var path = PathUtil.Normalize(request.Path);
            if (path.Length == 0) continue;
            var kind = probe(path);
            if (kind == PathKind.Missing) continue;
            OpenTarget target;
            if (kind == PathKind.File || (request.Select && !PathUtil.IsRoot(path)))
                target = new OpenTarget(PathUtil.Parent(path), path);
            else
                target = new OpenTarget(path);

            if (seen.TryGetValue(target.Folder, out var index))
            {
                if (targets[index].SelectItem == null && target.SelectItem != null) targets[index] = target;
                continue;
            }
            if (targets.Count >= MaxOpen) continue; // the rest may still name a folder already open (merged above)
            seen[target.Folder] = targets.Count;
            targets.Add(target);
        }
        return targets;
    }
}

/// <summary>
/// Holds what arrives before the app is ready (the saved windows are not back yet) and hands it over, in order, once it is; after that
/// everything passes straight through. Thread safe: hand-overs arrive on a pipe thread.
/// </summary>
public sealed class OpenQueue<T>(int limit = OpenPaths.MaxOpen)
{
    private readonly object gate = new();
    private readonly List<T> held = [];
    private Action<IReadOnlyList<T>>? handler;

    public int Held { get { lock (gate) return held.Count; } }
    public bool IsReady { get { lock (gate) return handler != null; } }

    /// <summary>Held until <see cref="Ready"/>; only the first <c>limit</c> are kept. Once ready, delivered at once.</summary>
    public void Add(IReadOnlyList<T> items)
    {
        if (items.Count == 0) return;
        Action<IReadOnlyList<T>>? now;
        lock (gate)
        {
            now = handler;
            if (now == null)
            {
                held.AddRange(items.Take(Math.Max(0, limit - held.Count)));
                return;
            }
        }
        now(items);
    }

    /// <summary>From now on <paramref name="deliver"/> gets everything; what was held comes first.</summary>
    public void Ready(Action<IReadOnlyList<T>> deliver)
    {
        List<T> pending;
        lock (gate)
        {
            handler = deliver;
            pending = [.. held];
            held.Clear();
        }
        if (pending.Count > 0) deliver(pending);
    }
}

/// <summary>What a second launch tells the running app: its arguments and the folder it was started in.</summary>
public sealed record HandOver(IReadOnlyList<string> Arguments, string WorkingFolder)
{
    public const int MaxArguments = 2000;
    public const int MaxLength = 1 << 20;

    /// <summary>One line of JSON (no line break inside).</summary>
    public string Encode() => JsonSerializer.Serialize(new { args = Arguments, cwd = WorkingFolder });

    public static HandOver? TryParse(string line)
    {
        if (line.Length is 0 or > MaxLength) return null;
        try
        {
            using var document = JsonDocument.Parse(line);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object || !root.TryGetProperty("args", out var args) || args.ValueKind != JsonValueKind.Array
                || args.GetArrayLength() > MaxArguments) return null;
            var list = new List<string>();
            foreach (var item in args.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.String) return null;
                list.Add(item.GetString()!);
            }
            var cwd = root.TryGetProperty("cwd", out var c) && c.ValueKind == JsonValueKind.String ? c.GetString()! : "";
            return new HandOver(list, cwd);
        }
        catch (JsonException) { return null; }
    }
}

/// <summary>The name that makes two launches "the same app": one per user data folder (a test's app has its own).</summary>
public static class InstanceKey
{
    public static string For(string userData)
    {
        var bytes = SHA256.HashData(Encoding.UTF8.GetBytes(PathUtil.Normalize(userData).ToLowerInvariant()));
        return Convert.ToHexString(bytes, 0, 8).ToLowerInvariant();
    }
}
