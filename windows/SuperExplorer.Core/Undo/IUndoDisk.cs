namespace SuperExplorer.Core;

/// <summary>How a move without replacing ended.</summary>
public enum MoveAnswer { Done, NameTaken, FolderMissing, OtherDrive, Failed }

/// <summary>
/// The disk, for <see cref="UndoEngine"/>. The app's is in <c>SuperExplorer.Shell</c> (real files, the real Recycle Bin or its
/// stand-in); a test uses the same one on a throwaway folder. Every call blocks: run the engine off the UI thread.
/// Nothing here may ever replace an existing item.
/// </summary>
public interface IUndoDisk
{
    /// <summary>Who is at the path (volume + file id); null when nothing is.</summary>
    FileIdentity? Identify(string path);

    /// <summary>The child of <paramref name="folder"/> that has this identity (an item renamed behind our back); null if none.</summary>
    string? FindByIdentity(FileIdentity identity, string folder);

    bool Exists(string path);

    /// <summary>Moves one item (a rename is a move in the same folder), refusing — never replacing — when the target name is taken.</summary>
    MoveAnswer MoveExclusive(string from, string to, out string? problem);

    /// <summary>Copies a whole item to <paramref name="to"/> (a name that is free), checks the copy, and only then removes the original.</summary>
    string? MoveAcrossDrives(string from, string to);

    /// <summary>Sends an item to the Recycle Bin. <paramref name="bin"/> = where the bin put it, when it says.</summary>
    string? Trash(string path, out string? bin);

    /// <summary>Puts an item back from the Recycle Bin to <paramref name="original"/>; null, or why not. The bin's name for it may be null.</summary>
    string? Restore(string? bin, string original, out bool notInBin);

    /// <summary>Where the item is in the bin now: the bin's path, found by identity (or by the original path when it was never known); null if it is not there.</summary>
    string? FindInBin(string? bin, string original, FileIdentity? identity);
}
