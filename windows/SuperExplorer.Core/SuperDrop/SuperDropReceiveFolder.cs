using System.Text.Json;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>The saved choice (§16.6): a null path = Downloads. <see cref="ToldAbout"/> is the folder the person was already told was unusable (told once).</summary>
public sealed record SuperDropReceiveChoice(string? Path = null, string? ToldAbout = null)
{
    public string ToJson() => SuperDropStoreJson.Write(w =>
    {
        w.WriteStartObject();
        if (Path is not null) w.WriteString("path", Path);
        if (ToldAbout is not null) w.WriteString("toldAbout", ToldAbout);
        w.WriteEndObject();
    });

    /// <summary>A damaged file is no choice (Downloads).</summary>
    public static SuperDropReceiveChoice FromJson(string? json)
    {
        var root = SuperDropStoreJson.Parse(json, out var doc);
        using (doc) return root is { } r ? new(SuperDropStoreJson.Str(r, "path"), SuperDropStoreJson.Str(r, "toldAbout")) : new();
    }
}

/// <summary>Why a chosen folder cannot be used.</summary>
public enum SuperDropReceiveProblem { Missing, NotAFolder, NotWritable }

public static class SuperDropReceiveProblems
{
    /// <summary>Plain words, for the line in Settings and on the map.</summary>
    public static string Sentence(this SuperDropReceiveProblem problem, string folderName) => problem switch
    {
        SuperDropReceiveProblem.Missing => $"“{folderName}” is not there any more, so received files go to Downloads.",
        SuperDropReceiveProblem.NotAFolder => $"“{folderName}” is not a folder, so received files go to Downloads.",
        _ => $"“{folderName}” can’t be written to, so received files go to Downloads.",
    };
}

/// <summary>Where files go right now.</summary>
public sealed record SuperDropReceiveResolution(string Folder, string? UnusablePath, SuperDropReceiveProblem? UnusableProblem, bool IsChosen);

/// <summary>The decision of §16.6. The disk is not touched here: the host answers "what is wrong with this folder" through <c>problemOf</c>.</summary>
public static class SuperDropReceiveFolder
{
    public const string Name = "superdrop-receive";

    /// <summary>The folder in use: the chosen one when nothing is wrong with it, else <paramref name="downloads"/>.</summary>
    public static SuperDropReceiveResolution Resolve(SuperDropReceiveChoice choice, string downloads, Func<string, SuperDropReceiveProblem?> problemOf)
    {
        if (string.IsNullOrEmpty(choice.Path)) return new(downloads, null, null, false);
        var problem = problemOf(choice.Path);
        return problem is null ? new(choice.Path, null, null, true) : new(downloads, choice.Path, problem, false);
    }

    /// <summary>The problem the person must be told about now, or null (nothing is wrong, or they were told already, §16.6).</summary>
    public static (string Path, SuperDropReceiveProblem Problem)? Notice(SuperDropReceiveResolution resolution, SuperDropReceiveChoice choice) =>
        resolution.UnusablePath is { } path && resolution.UnusableProblem is { } p && choice.ToldAbout != path ? (path, p) : null;

    /// <summary>What the choice becomes when it is looked at: told once about an unusable folder, forgotten again when the folder works.</summary>
    public static SuperDropReceiveChoice Noting(SuperDropReceiveChoice choice, SuperDropReceiveResolution resolution) =>
        choice with { ToldAbout = resolution.UnusablePath };
}

/// <summary>The store both the app and the helper read.</summary>
public sealed class SuperDropReceiveStore
{
    private readonly ISuperDropJsonFiles _files;
    public bool ReadOnly { get; }

    public SuperDropReceiveStore(ISuperDropJsonFiles files, bool readOnly = false)
    {
        _files = files;
        ReadOnly = readOnly;
    }

    public SuperDropReceiveChoice Choice() => SuperDropReceiveChoice.FromJson(_files.Read(SuperDropReceiveFolder.Name));

    public void Save(SuperDropReceiveChoice choice)
    {
        if (ReadOnly || choice == Choice()) return;
        _files.Write(SuperDropReceiveFolder.Name, choice.ToJson());
    }

    public SuperDropReceiveResolution Resolve(string downloads, Func<string, SuperDropReceiveProblem?> problemOf) =>
        SuperDropReceiveFolder.Resolve(Choice(), downloads, problemOf);
}
