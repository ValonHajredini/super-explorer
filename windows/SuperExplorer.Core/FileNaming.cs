namespace SuperExplorer.Core;

/// <summary>Why a typed name cannot be used.</summary>
public enum NameProblem { Empty, Dots, ForbiddenCharacter, ControlCharacter, TrailingDotOrSpace, Reserved, TooLong }

/// <summary>
/// What Windows lets an item be called, and how two names compare. The same job as the Mac's <c>FileNaming</c>; the rules
/// themselves are Windows'. Everything that creates or renames an item asks <see cref="Problem"/> first and shows
/// <see cref="Message"/>.
/// </summary>
public static class FileNaming
{
    /// <summary>The longest name NTFS takes, in UTF-16 units.</summary>
    public const int MaxNameLength = 255;

    private const string Forbidden = "\\/:*?\"<>|";

    private static readonly HashSet<string> Devices = new(StringComparer.OrdinalIgnoreCase)
    {
        "CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$",
        "COM0", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9", "COM¹", "COM²", "COM³",
        "LPT0", "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9", "LPT¹", "LPT²", "LPT³",
    };

    /// <summary>
    /// The device name a name collides with, or null. Windows looks only at what is before the first dot, spaces at its end
    /// aside: "nul", "Nul.txt" and "CON .tar.gz" are all the device.
    /// </summary>
    public static string? ReservedName(string name)
    {
        var dot = name.IndexOf('.');
        var stem = (dot < 0 ? name : name[..dot]).TrimEnd(' ');
        return Devices.TryGetValue(stem, out var device) ? device : null;
    }

    /// <summary>Null when <paramref name="name"/> may be given to a file or folder.</summary>
    public static NameProblem? Problem(string name)
    {
        if (string.IsNullOrWhiteSpace(name)) return NameProblem.Empty;
        if (name is "." or "..") return NameProblem.Dots;
        if (name.Any(c => c < ' ')) return NameProblem.ControlCharacter;
        if (name.Any(Forbidden.Contains)) return NameProblem.ForbiddenCharacter;
        if (name[^1] is '.' or ' ') return NameProblem.TrailingDotOrSpace;
        if (ReservedName(name) != null) return NameProblem.Reserved;
        return name.Length > MaxNameLength ? NameProblem.TooLong : null;
    }

    /// <summary>The sentence the user reads (<paramref name="name"/> is what they typed).</summary>
    public static string Message(NameProblem problem, string name) => problem switch
    {
        NameProblem.Empty => "The name can’t be empty.",
        NameProblem.Dots => $"“{name}” can’t be used as a name.",
        NameProblem.ForbiddenCharacter => $"The name “{name}” can’t be used. Names can’t contain any of these characters: \\ / : * ? \" < > |",
        NameProblem.ControlCharacter => "A name can’t contain a tab, a line break or another control character.",
        NameProblem.TrailingDotOrSpace => $"The name “{name}” can’t be used. A name can’t end with a dot or a space.",
        NameProblem.Reserved => $"The name “{name}” can’t be used. Windows keeps “{ReservedName(name)}” for a device.",
        _ => $"The name “{name}” is too long. Use a name with fewer characters.",
    };

    /// <summary>The sentence for a name another item of the folder already has (whatever its case).</summary>
    public static string TakenMessage(string name) => $"There is already an item named “{name}” in this folder.";
}
