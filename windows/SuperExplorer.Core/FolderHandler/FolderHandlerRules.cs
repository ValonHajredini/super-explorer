namespace SuperExplorer.Core;

/// <summary>The registry keys of the folder handler (all under <c>HKEY_CURRENT_USER</c>: no administrator needed).</summary>
public static class FolderHandlerKeys
{
    /// <summary>The class of every folder on a disk. Its <c>shell</c> key's default value names the verb a double-click runs.</summary>
    public const string Directory = @"Software\Classes\Directory";
    /// <summary>The class of a drive's root.</summary>
    public const string Drive = @"Software\Classes\Drive";
    /// <summary>Explorer's own "open a new window" class, the one the Win+E key goes through (third parties' findings, not Microsoft's word).</summary>
    public const string WinE = @"Software\Classes\CLSID\{52205fd8-5dfb-447d-801a-d0b52f2e83e1}";
    /// <summary>Everything the handler may touch; <see cref="RegistryGuard"/> refuses any other key.</summary>
    public static readonly string[] Roots = [Directory, Drive, WinE];

    /// <summary>Our verb under <c>Directory\shell</c> and <c>Drive\shell</c>.</summary>
    public const string VerbName = "SuperExplorer";
    public const string VerbTitle = "Open in Super Explorer";
    public const string WinEVerb = "opennewwindow";
    /// <summary>The value that makes Windows run the command line next to it instead of the COM class Explorer has registered.</summary>
    public const string DelegateExecute = "DelegateExecute";

    public static string Shell(string root) => root + @"\shell";
    public static string Verb(string root) => Shell(root) + "\\" + VerbName;
    public static string VerbCommand(string root) => Verb(root) + @"\command";
    public static string WinECommand => WinE + @"\shell\" + WinEVerb + @"\command";
}

/// <summary>One of the three places we may take over, as it is now.</summary>
/// <param name="VerbIsOurs">Our verb is there and its command line is ours.</param>
/// <param name="DefaultIsOurs">The place's default verb is ours (a double-click reaches us).</param>
/// <param name="Other">The program that holds the place instead of us (the file name of its command), else null.</param>
/// <param name="HasOurs">Anything of ours is there, also what cannot be reached any more (an entry another program overrode).</param>
public sealed record HandlerSlot(bool VerbIsOurs, bool DefaultIsOurs, string? Other, bool HasOurs);

public sealed record FolderHandlerState(HandlerSlot Folders, HandlerSlot Drives, HandlerSlot WinE)
{
    /// <summary>
    /// The switch is on: a double-click on a folder (or a drive, or Win+E) really reaches us. Our verb alone is not that: the installer's
    /// "Open in Super Explorer" right-click line writes the same verb without making it the default, and the box must not read "on"
    /// while Explorer still opens every folder.
    /// </summary>
    public bool IsOn => Folders.DefaultIsOurs || Drives.DefaultIsOurs || WinE.DefaultIsOurs;
    /// <summary>Anything of ours is there, also what is not the default: what switching off has to clean up.</summary>
    public bool HasAnything => Folders.HasOurs || Drives.HasOurs || WinE.HasOurs;
    /// <summary>The first program that holds a place we would take, for "Now: …".</summary>
    public string? OtherName => Folders.Other ?? Drives.Other ?? WinE.Other;
    public IEnumerable<HandlerSlot> Slots => [Folders, Drives, WinE];
}

/// <summary>What switching it on did: the state afterwards, and the places left alone because another program holds them.</summary>
public sealed record FolderHandlerResult(FolderHandlerState State, IReadOnlyList<string> Skipped);

/// <summary>
/// "Open folders in Super Explorer": what to read, write and remove. Pure: the registry is <see cref="IRegistryStore"/>. The state is
/// always read afresh from it, never remembered. Another program's value is never overwritten and never removed.
/// </summary>
public static class FolderHandlerRules
{
    /// <summary>The marker our command lines carry; it is what makes a command "ours", wherever the program has moved to.</summary>
    public const string Marker = "--folder-handler";

    /// <summary>The command of a folder's or drive's verb.</summary>
    public static string FolderCommand(string exe) => $"\"{exe}\" {Marker} \"%1\"";
    /// <summary>The command Win+E runs (it passes no folder).</summary>
    public static string WinECommand(string exe) => $"\"{exe}\" {Marker}";

    public static bool IsOurCommand(string? command) =>
        command != null && (command.Contains(" " + Marker + " ", StringComparison.OrdinalIgnoreCase)
            || command.EndsWith(" " + Marker, StringComparison.OrdinalIgnoreCase));

    /// <summary>The program a command line runs, by its file name: <c>"C:\x\Forklift.exe" "%1"</c> → <c>Forklift</c>.</summary>
    public static string ProgramOf(string command)
    {
        var text = command.Trim();
        var exe = text.StartsWith('"') ? text[1..].Split('"')[0] : text.Split(' ')[0];
        var name = Path.GetFileNameWithoutExtension(exe.Replace('/', '\\').Split('\\')[^1]);
        return string.IsNullOrWhiteSpace(name) ? command.Trim() : name;
    }

    // MARK: reading

    public static FolderHandlerState Read(IRegistryStore registry) =>
        new(ReadClass(registry, FolderHandlerKeys.Directory), ReadClass(registry, FolderHandlerKeys.Drive), ReadWinE(registry));

    private static HandlerSlot ReadClass(IRegistryStore registry, string root)
    {
        var verbCommand = registry.GetValue(FolderHandlerKeys.VerbCommand(root), "");
        var verbIsOurs = IsOurCommand(verbCommand);
        var current = registry.GetValue(FolderHandlerKeys.Shell(root), "");
        var hasDefault = !string.IsNullOrWhiteSpace(current);
        var isOurName = hasDefault && current!.Equals(FolderHandlerKeys.VerbName, StringComparison.OrdinalIgnoreCase);
        string? other = null;
        if (hasDefault && !isOurName)
            other = registry.GetValue(FolderHandlerKeys.Shell(root) + "\\" + current + @"\command", "") is { } theirs && !string.IsNullOrWhiteSpace(theirs)
                ? ProgramOf(theirs) : current;
        else if (isOurName && !verbIsOurs && !string.IsNullOrWhiteSpace(verbCommand)) other = ProgramOf(verbCommand!); // someone else's verb under our name
        // our name in the default with no verb at all: what is left of an entry that was half removed — ours to clean up
        var dangling = isOurName && !registry.KeyExists(FolderHandlerKeys.Verb(root));
        // a dangling default of our name counts as the default being ours: the box shows it, so unticking cleans it up
        return new HandlerSlot(verbIsOurs, (verbIsOurs || dangling) && isOurName, other, verbIsOurs || dangling);
    }

    private static HandlerSlot ReadWinE(IRegistryStore registry)
    {
        var command = registry.GetValue(FolderHandlerKeys.WinECommand, "");
        if (string.IsNullOrWhiteSpace(command)) return new HandlerSlot(false, false, null, false);
        var ours = IsOurCommand(command);
        return new HandlerSlot(ours, ours, ours ? null : ProgramOf(command), ours);
    }

    // MARK: switching on

    /// <summary>
    /// Writes our verb and makes it the default for folders and for drives, and takes over Win+E. A place another program already
    /// holds (a default verb of its own, a Win+E command of its own) is left exactly as it is and named in <c>Skipped</c>.
    /// </summary>
    public static FolderHandlerResult Enable(IRegistryStore registry, string exe)
    {
        var before = Read(registry);
        var skipped = new List<string>();
        EnableClass(registry, FolderHandlerKeys.Directory, exe, before.Folders, "folders", skipped);
        EnableClass(registry, FolderHandlerKeys.Drive, exe, before.Drives, "drives", skipped);
        if (before.WinE.Other is { } other) skipped.Add($"Win+E is used by {other}; it was left alone.");
        else
        {
            registry.SetValue(FolderHandlerKeys.WinECommand, "", WinECommand(exe));
            registry.SetValue(FolderHandlerKeys.WinECommand, FolderHandlerKeys.DelegateExecute, "");
        }
        return new FolderHandlerResult(Read(registry), skipped);
    }

    private static void EnableClass(IRegistryStore registry, string root, string exe, HandlerSlot slot, string what, List<string> skipped)
    {
        if (slot.Other is { } other)
        {
            skipped.Add($"{char.ToUpperInvariant(what[0])}{what[1..]} open in {other}; they were left alone.");
            return;
        }
        registry.SetValue(FolderHandlerKeys.Verb(root), "", FolderHandlerKeys.VerbTitle);
        registry.SetValue(FolderHandlerKeys.VerbCommand(root), "", FolderCommand(exe));
        registry.SetValue(FolderHandlerKeys.Shell(root), "", FolderHandlerKeys.VerbName); // last: the verb exists before it becomes the default
    }

    // MARK: switching off

    /// <summary>Removes every value that is ours and nothing else; keys left empty go too, keys with anything else in them stay.</summary>
    public static FolderHandlerState Disable(IRegistryStore registry)
    {
        var state = Read(registry);
        if (state.Folders.HasOurs) DisableClass(registry, FolderHandlerKeys.Directory);
        if (state.Drives.HasOurs) DisableClass(registry, FolderHandlerKeys.Drive);
        if (state.WinE.HasOurs)
        {
            var command = FolderHandlerKeys.WinECommand;
            registry.DeleteValue(command, FolderHandlerKeys.DelegateExecute);
            registry.DeleteValue(command, "");
            RemoveEmpty(registry, command, FolderHandlerKeys.WinE);
        }
        return Read(registry);
    }

    private static void DisableClass(IRegistryStore registry, string root)
    {
        var shell = FolderHandlerKeys.Shell(root);
        // the default goes only while it names our verb, never when another program has taken it since
        if (registry.GetValue(shell, "")?.Equals(FolderHandlerKeys.VerbName, StringComparison.OrdinalIgnoreCase) == true
            && (IsOurCommand(registry.GetValue(FolderHandlerKeys.VerbCommand(root), "")) || !registry.KeyExists(FolderHandlerKeys.Verb(root))))
            registry.DeleteValue(shell, "");
        if (IsOurCommand(registry.GetValue(FolderHandlerKeys.VerbCommand(root), "")))
        {
            registry.DeleteValue(FolderHandlerKeys.VerbCommand(root), "");
            registry.DeleteValue(FolderHandlerKeys.Verb(root), "");
        }
        RemoveEmpty(registry, FolderHandlerKeys.VerbCommand(root), root);
    }

    /// <summary>Deletes <paramref name="key"/> if it is empty, then each key above it up to and including <paramref name="top"/>.</summary>
    private static void RemoveEmpty(IRegistryStore registry, string key, string top)
    {
        var current = key;
        while (true)
        {
            if (registry.KeyExists(current) && !registry.DeleteKeyIfEmpty(current)) return;
            if (current.Equals(top, StringComparison.OrdinalIgnoreCase)) return;
            var cut = current.LastIndexOf('\\');
            if (cut < 0) return;
            current = current[..cut];
            if (!current.StartsWith(top, StringComparison.OrdinalIgnoreCase)) return;
        }
    }
}
