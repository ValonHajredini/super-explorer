using System.Runtime.InteropServices;
using SuperExplorer.Core;
using Windows.Win32;

namespace SuperExplorer.Shell;

/// <summary>
/// The disk for <see cref="UndoEngine"/>: real files, the real Recycle Bin (or, with <see cref="RecycleFolder"/>, the folder that
/// stands in for it under test). Blocking. Nothing here ever replaces an item: a move is <c>MoveFileEx</c> without the replace flag,
/// a copy across drives takes a name that is free, and a restore from the real Recycle Bin is the shell's own "Restore", which
/// itself refuses a taken place.
/// </summary>
public sealed class UndoDisk(string? recycleFolder, string home) : IUndoDisk
{
    private const int NotSameDevice = 17, FileExists = 80, AlreadyExists = 183, PathNotFound = 3, FileNotFound = 2;
    private readonly FileProbe probe = new();

    public FileIdentity? Identify(string path) => probe.Look(path, followLink: false)?.Identity;

    public bool Exists(string path) => Path.Exists(PathUtil.ForApi(path));

    public string? FindByIdentity(FileIdentity identity, string folder)
    {
        try
        {
            var count = 0;
            foreach (var child in Directory.EnumerateFileSystemEntries(PathUtil.ForApi(folder)))
            {
                if (++count > 20000) break;
                var path = PathUtil.Normalize(child.StartsWith(@"\\?\") ? child[4..] : child);
                if (Identify(path) == identity) return path;
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        return null;
    }

    public unsafe MoveAnswer MoveExclusive(string from, string to, out string? problem)
    {
        problem = null;
        bool moved;
        fixed (char* f = PathUtil.Extended(from))
        fixed (char* t = PathUtil.Extended(to))
            moved = PInvoke.MoveFileEx(f, t, default); // no replace flag: a taken name is refused
        if (moved) return MoveAnswer.Done;
        var error = Marshal.GetLastPInvokeError();
        switch (error)
        {
            case FileExists or AlreadyExists: return MoveAnswer.NameTaken;
            case PathNotFound or FileNotFound when !Exists(PathUtil.Parent(to)): return MoveAnswer.FolderMissing;
            case NotSameDevice: return MoveAnswer.OtherDrive;
        }
        problem = $"“{PathUtil.Name(from)}” couldn’t be moved. {new System.ComponentModel.Win32Exception(error).Message}";
        return MoveAnswer.Failed;
    }

    public string? MoveAcrossDrives(string from, string to)
    {
        var name = PathUtil.Name(from);
        // never over anything: and only a copy made here is ever taken away again
        if (Exists(to)) return $"There is already an item named “{PathUtil.Name(to)}” there.";
        try
        {
            var before = FileStamp.Of(from);
            CopyTree(PathUtil.ForApi(from), PathUtil.ForApi(to));
            // any doubt keeps the original and takes the copy away again
            if (before == null || FileStamp.Of(to) != before)
            {
                Remove(to);
                return $"“{name}” couldn’t be moved: the copy did not match the original, so the original was kept.";
            }
            Remove(from);
            return null;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            try { Remove(to); } catch (Exception) { }
            return $"“{name}” couldn’t be moved to the other drive. {error.Message}";
        }
    }

    private static void CopyTree(string from, string to)
    {
        if (File.Exists(from))
        {
            File.Copy(from, to, overwrite: false);
            return;
        }
        Directory.CreateDirectory(to); // the caller checked the name is free
        foreach (var child in Directory.EnumerateFileSystemEntries(from))
            CopyTree(child, Path.Combine(to, Path.GetFileName(child)));
        Directory.SetCreationTimeUtc(to, Directory.GetCreationTimeUtc(from));
    }

    private static void Remove(string path)
    {
        var api = PathUtil.ForApi(path);
        if (File.Exists(api))
        {
            File.SetAttributes(api, FileAttributes.Normal);
            File.Delete(api);
        }
        else if (Directory.Exists(api))
        {
            foreach (var entry in new DirectoryInfo(api).EnumerateFileSystemInfos("*", SearchOption.AllDirectories)) entry.Attributes = FileAttributes.Normal;
            Directory.Delete(api, recursive: true);
        }
    }

    // MARK: the Recycle Bin

    public string? Trash(string path, out string? bin)
    {
        bin = null;
        var operations = FileOperations.Create(recycleFolder, home, 0);
        var result = new FileOperations { RecycleFolder = recycleFolder, Protected = operations.Protected, NoProgressWindow = true }
            .RecycleAsync([path]).GetAwaiter().GetResult();
        if (result.Failures.Count > 0)
        {
            var (_, detail) = FileOpMessages.For(result.Failures, FileOpAction.Recycle);
            return detail;
        }
        if (result.Done.Count == 0) return $"“{PathUtil.Name(path)}” couldn’t be moved to the Recycle Bin.";
        bin = result.Done[0].To;
        return null;
    }

    public string? FindInBin(string? bin, string original, FileIdentity? identity)
    {
        if (bin != null && Identify(bin) is { } there && (identity == null || there == identity)) return bin;
        if (recycleFolder != null)
        {
            return identity is { } id ? FindByIdentity(id, PathUtil.Normalize(recycleFolder)) : null;
        }
        return RealBin.Find(bin, original);
    }

    public string? Restore(string? bin, string original, out bool notInBin)
    {
        notInBin = false;
        if (bin == null) { notInBin = true; return $"“{PathUtil.Name(original)}” is no longer in the Recycle Bin."; }
        if (recycleFolder != null)
        {
            // the stand-in bin is a folder: putting an item back is a move that never replaces
            return MoveExclusive(bin, original, out var problem) switch
            {
                MoveAnswer.Done => null,
                MoveAnswer.NameTaken => $"There is already an item named “{PathUtil.Name(original)}” there.",
                MoveAnswer.OtherDrive => MoveAcrossDrives(bin, original),
                _ => problem ?? $"“{PathUtil.Name(original)}” couldn’t be put back.",
            };
        }
        var answer = RealBin.Restore(bin, original);
        if (answer == RealBin.NotThere) notInBin = true;
        return answer == null ? null : answer == RealBin.NotThere ? "" : answer;
    }
}

/// <summary>The real Recycle Bin, through the shell's own folder (<c>Shell.Application</c>, the bin's namespace): looked up by the bin's name for the item, then restored with the shell's "undelete".</summary>
internal static class RealBin
{
    public const string NotThere = "\0not-in-bin";

    private static T OnStaThread<T>(Func<T> work, T fallback)
    {
        T answer = fallback;
        var thread = new Thread(() =>
        {
            try { answer = work(); }
            catch (Exception) { /* the shell said no: fallback */ }
        }) { Name = "recycle bin", IsBackground = true };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        return thread.Join(TimeSpan.FromSeconds(30)) ? answer : fallback;
    }

    private static dynamic? Item(dynamic folder, string? bin, string original)
    {
        foreach (dynamic item in folder.Items())
        {
            string path = item.Path;
            if (bin != null && string.Equals(path.TrimEnd('\\'), bin.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase)) return item;
        }
        // the bin's name was never known: by where it was deleted from and its name
        var name = PathUtil.Name(original);
        var parent = PathUtil.Parent(original);
        foreach (dynamic item in folder.Items())
        {
            string from = item.ExtendedProperty("System.Recycle.DeletedFrom") ?? "";
            string shown = item.Name;
            if (PathUtil.Same(from, parent) && (string.Equals(shown, name, StringComparison.OrdinalIgnoreCase)
                || string.Equals(shown, Path.GetFileNameWithoutExtension(name), StringComparison.OrdinalIgnoreCase)))
                return item;
        }
        return null;
    }

    public static string? Find(string? bin, string original) => OnStaThread<string?>(() =>
    {
        dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("Shell.Application")!)!;
        dynamic folder = shell.NameSpace(10); // ssfBITBUCKET
        dynamic? item = Item(folder, bin, original);
        return item == null ? null : (string)item.Path;
    }, null);

    /// <summary>Null = put back; <see cref="NotThere"/>; or a sentence.</summary>
    public static string? Restore(string bin, string original) => OnStaThread<string?>(() =>
    {
        dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("Shell.Application")!)!;
        dynamic folder = shell.NameSpace(10);
        dynamic? item = Item(folder, bin, original);
        if (item == null) return NotThere;
        item.InvokeVerb("undelete");
        // the shell does it on its own time
        for (var i = 0; i < 100 && !Path.Exists(PathUtil.ForApi(original)); i++) Thread.Sleep(50);
        return Path.Exists(PathUtil.ForApi(original)) ? null : $"“{PathUtil.Name(original)}” couldn’t be put back from the Recycle Bin.";
    }, $"“{PathUtil.Name(original)}” couldn’t be put back from the Recycle Bin.");
}
