using System.Diagnostics;
using System.Text.Json;
using SuperExplorer.Core;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>
/// The ledger of working folders (the Mac's <c>StagingLedger</c>): every hidden <c>.se-…</c> folder a receive makes is written here BEFORE it exists, so a crash's leftovers are
/// found at the next start and removed — exactly the folders named here, never one found by pattern, never one of another live process, and never one a paused transfer
/// (§13.5) still needs (the caller says which with <c>keep</c>). One file per process kind (<c>staging.json</c> for the app, another name for the helper): two processes never write one JSON file.
/// </summary>
public sealed class SuperDropStagingLedger
{
    private readonly string _file;
    private readonly object _lock = new();

    public SuperDropStagingLedger(string userDataFolder, string fileName = "staging.json") =>
        _file = Path.Combine(userDataFolder, "superdrop", fileName);

    public string FilePath => _file;

    private sealed record Entry(string Holder, int Pid, long Started);

    private static (int Pid, long Started) Self()
    {
        using var me = Process.GetCurrentProcess();
        return (me.Id, me.StartTime.ToFileTimeUtc());
    }

    private static bool Alive(int pid, long started)
    {
        try { using var p = Process.GetProcessById(pid); return !p.HasExited && p.StartTime.ToFileTimeUtc() == started; }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException) { return false; }
        catch (System.ComponentModel.Win32Exception) { return true; }
    }

    private List<Entry> Load()
    {
        try
        {
            if (!File.Exists(_file)) return [];
            using var document = JsonDocument.Parse(SuperDropFileIo.ReadAllText(_file));
            var list = new List<Entry>();
            foreach (var e in document.RootElement.GetProperty("holders").EnumerateArray())
            {
                try { list.Add(new Entry(e.GetProperty("holder").GetString()!, e.GetProperty("pid").GetInt32(), e.GetProperty("started").GetInt64())); }
                catch (Exception x) when (x is KeyNotFoundException or InvalidOperationException or FormatException) { } // one bad row never costs the good ones
            }
            return list;
        }
        catch (Exception e) when (e is JsonException or IOException or UnauthorizedAccessException or KeyNotFoundException or InvalidOperationException) { return []; }
    }

    private void Save(List<Entry> entries)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(_file)!);
        var json = JsonSerializer.Serialize(new { version = 1, holders = entries.Select(e => new { holder = e.Holder, pid = e.Pid, started = e.Started }) });
        var temporary = Path.Combine(Path.GetDirectoryName(_file)!, "." + Guid.NewGuid().ToString("N")[..8] + ".tmp");
        File.WriteAllText(temporary, json);
        SuperDropFileIo.Replace(temporary, _file);
    }

    /// <summary>Writes the holder into the ledger. Call it before the folder is made.</summary>
    public void Register(string holder)
    {
        lock (_lock)
        {
            var entries = Load();
            var (pid, started) = Self();
            entries.RemoveAll(e => PathUtil.Comparer.Equals(e.Holder, holder));
            entries.Add(new Entry(holder, pid, started));
            Save(entries);
        }
    }

    /// <summary>The holder is gone or its contents have landed: it leaves the ledger.</summary>
    public void Release(string holder)
    {
        lock (_lock)
        {
            var entries = Load();
            if (entries.RemoveAll(e => PathUtil.Comparer.Equals(e.Holder, holder)) > 0) Save(entries);
        }
    }

    public IReadOnlyList<string> Holders() { lock (_lock) return Load().Select(e => e.Holder).ToList(); }

    /// <summary>
    /// Removes the working folders of runs that are over. <paramref name="keep"/> is asked for each such holder (a paused transfer's, §13.5): true = left alone, still in the ledger.
    /// Returns the folders that were removed.
    /// </summary>
    public IReadOnlyList<string> Sweep(Func<string, bool>? keep = null)
    {
        var removed = new List<string>();
        lock (_lock)
        {
            var entries = Load();
            var kept = new List<Entry>();
            foreach (var e in entries)
            {
                if (Alive(e.Pid, e.Started)) { kept.Add(e); continue; } // another live process's (or ours): never touched
                var exists = Directory.Exists(PathUtil.Extended(e.Holder));
                if (exists && keep?.Invoke(e.Holder) == true) { kept.Add(e); continue; }
                if (exists)
                {
                    try { SuperDropDelete.Tree(e.Holder); removed.Add(e.Holder); }
                    catch (Exception x) when (x is IOException or UnauthorizedAccessException) { kept.Add(e); } // busy: the next start tries again
                }
            }
            if (kept.Count != entries.Count || removed.Count > 0) Save(kept);
        }
        return removed;
    }
}

/// <summary>Removing a tree for good: read-only is cleared, a link (junction, symbolic link) is removed itself and never entered.</summary>
internal static class SuperDropDelete
{
    public static void Tree(string path)
    {
        var extended = PathUtil.Extended(path);
        FileAttributes attributes;
        try { attributes = File.GetAttributes(extended); }
        catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException) { return; }
        if (attributes.HasFlag(FileAttributes.ReparsePoint))
        {
            if (attributes.HasFlag(FileAttributes.Directory)) Directory.Delete(extended, false); else { File.SetAttributes(extended, FileAttributes.Normal); File.Delete(extended); }
            return;
        }
        if (attributes.HasFlag(FileAttributes.Directory))
        {
            foreach (var child in Directory.EnumerateFileSystemEntries(extended).ToList()) Tree(PathUtil.Combine(path, Path.GetFileName(child)));
            File.SetAttributes(extended, FileAttributes.Directory);
            Directory.Delete(extended, false);
        }
        else
        {
            if (attributes != FileAttributes.Normal) File.SetAttributes(extended, FileAttributes.Normal);
            File.Delete(extended);
        }
    }
}
