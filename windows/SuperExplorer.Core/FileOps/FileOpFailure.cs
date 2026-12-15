namespace SuperExplorer.Core;

/// <summary>What an operation was doing when it failed (the wording follows it).</summary>
public enum FileOpAction { Copy, Move, Duplicate, Rename, Recycle, Delete, Create }

public enum FailureReason
{
    IntoItself, AccessDenied, NotFound, DiskFull, ReadOnlyDisk, PathTooLong, NameTaken, InUse, Protected, NameUnusable,
    CannotRecycle, TooLargeForDisk, Other,
}

/// <summary>One item an operation could not handle, and why, in a form that turns into a plain sentence.</summary>
public sealed record FileOpFailure(string Path, FailureReason Reason, int Code = 0)
{
    public string Name => PathUtil.Name(Path);

    /// <summary>A sentence of its own, when the reason has none ready-made (a refused batch rename, a message from Windows).</summary>
    public string? Text { get; init; }

    public static FileOpFailure FromHResult(string path, int hr) => new(path, ReasonOf(hr), hr);

    /// <summary>A Win32 or copy-engine HRESULT as a reason.</summary>
    public static FailureReason ReasonOf(int hr) => unchecked((uint)hr) switch
    {
        0x80070005 or 0x80270021 or 0x80270022 or 0x80270002 => FailureReason.AccessDenied,
        0x80070002 or 0x80070003 or 0x80270023 or 0x80270024 => FailureReason.NotFound,
        0x80070070 or 0x80070027 or 0x80270032 or 0x80270033 or 0x8027000E => FailureReason.DiskFull,
        0x80070013 or >= 0x8027000F and <= 0x80270014 => FailureReason.ReadOnlyDisk,
        0x800700CE or 0x8027001D or 0x8027001E or 0x8027003B or 0x8027003C => FailureReason.PathTooLong,
        0x800700B7 or 0x80070050 or >= 0x80270029 and <= 0x8027002C or 0x8027000B or 0x8027000C => FailureReason.NameTaken,
        0x80070020 or 0x80070021 or 0x80270027 or 0x80270028 => FailureReason.InUse,
        0x80270009 => FailureReason.IntoItself,
        >= 0x80270035 and <= 0x8027003A => FailureReason.CannotRecycle,
        0x8027000D => FailureReason.TooLargeForDisk,
        _ => FailureReason.Other,
    };

    public string Sentence => Text is { Length: > 0 } own ? own : Reason switch
    {
        FailureReason.IntoItself => "A folder can’t contain itself.",
        FailureReason.AccessDenied => "You don’t have permission to do that.",
        FailureReason.NotFound => "It isn’t there any more.",
        FailureReason.DiskFull => "There isn’t enough space on the disk.",
        FailureReason.ReadOnlyDisk => "The disk is read-only.",
        FailureReason.PathTooLong => "The name or path is too long.",
        FailureReason.NameTaken => "An item with that name already exists.",
        FailureReason.InUse => "It is in use by another program.",
        FailureReason.Protected => "Windows or your account needs it, so it is left alone.",
        FailureReason.NameUnusable => "It has a name Windows can’t handle safely, so it is left alone.",
        FailureReason.CannotRecycle => "The Recycle Bin can’t take it. Shift+Delete deletes it for good.",
        FailureReason.TooLargeForDisk => "It is too large for that disk.",
        _ => Code == 0 ? "Something went wrong." : $"Windows reported error 0x{Code:X8}.",
    };
}

/// <summary>The wording of a failure message: a bold first line and a sentence under it.</summary>
public static class FileOpMessages
{
    private static string Verb(FileOpAction action) => action switch
    {
        FileOpAction.Copy => "copy",
        FileOpAction.Move => "move",
        FileOpAction.Duplicate => "duplicate",
        FileOpAction.Rename => "rename",
        FileOpAction.Recycle => "move to the Recycle Bin",
        FileOpAction.Delete => "delete",
        _ => "create",
    };

    /// <summary><paramref name="failures"/> is never empty. One item names it; several count them and list the first few.</summary>
    public static (string Title, string Detail) For(IReadOnlyList<FileOpFailure> failures, FileOpAction action)
    {
        var verb = Verb(action);
        var first = failures[0];
        var passive = action == FileOpAction.Recycle ? "moved to the Recycle Bin" : action switch
        {
            FileOpAction.Copy => "copied",
            FileOpAction.Move => "moved",
            FileOpAction.Duplicate => "duplicated",
            FileOpAction.Rename => "renamed",
            FileOpAction.Delete => "deleted",
            _ => "created",
        };
        if (failures.Count == 1)
            return first.Reason == FailureReason.IntoItself
                ? ($"You can’t {verb} “{first.Name}” here because a folder can’t contain itself.", "")
                : ($"“{first.Name}” couldn’t be {passive}.", first.Sentence);
        var lines = failures.Take(5).Select(f => $"“{f.Name}”: {f.Sentence}").ToList();
        if (failures.Count > 5) lines.Add($"And {failures.Count - 5} more.");
        return ($"{failures.Count} items couldn’t be {passive}.", string.Join("\n", lines));
    }
}
