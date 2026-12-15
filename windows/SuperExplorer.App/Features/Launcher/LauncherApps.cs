using System.Diagnostics;
using Microsoft.Win32;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Launcher;

/// <summary>
/// Finds the apps the launcher knows (App Paths, the places an app is installed to, vswhere for Visual Studio) and names the apps in a set.
/// Every call here asks the disk or the registry: call it off the UI thread.
/// </summary>
internal static class LauncherApps
{
    /// <summary>Under <c>SE_LAUNCHER_DEFAULTS</c> a candidate is "installed" and is this system program: its icon is real, nothing of the developer's is shown.</summary>
    private static readonly Dictionary<string, string> StandIns = new(StringComparer.Ordinal)
    {
        ["terminal"] = @"%SystemRoot%\System32\cmd.exe",
        ["powershell"] = @"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe",
        ["vscode"] = @"%SystemRoot%\System32\notepad.exe",
        ["vs"] = @"%SystemRoot%\System32\mmc.exe",
        ["github-desktop"] = @"%SystemRoot%\System32\charmap.exe",
        ["fork"] = @"%SystemRoot%\System32\calc.exe",
        ["git-bash"] = @"%SystemRoot%\System32\taskmgr.exe",
    };

    /// <summary>The default set: the real detection, or the stand-in the test asked for.</summary>
    public static IReadOnlyList<LauncherItem> DefaultItems(AppEnvironment environment)
    {
        if (environment.LauncherDefaults is { } ids)
            return LauncherDefaults.Items(c => ids.Contains(c.Id, StringComparer.Ordinal) && StandIns.TryGetValue(c.Id, out var stand)
                ? Environment.ExpandEnvironmentVariables(stand) : null);
        return LauncherDefaults.Items(Find);
    }

    /// <summary>The program of a known app on this PC, or null.</summary>
    public static string? Find(LauncherAppCandidate candidate)
    {
        foreach (var exe in candidate.ExeNames)
            if (FromAppPaths(exe) is { } registered) return registered;
        foreach (var known in candidate.KnownPaths)
        {
            var path = Environment.ExpandEnvironmentVariables(known);
            if (!path.Contains('%') && File.Exists(path)) return path;
        }
        return candidate.Finder == LauncherFinder.VsWhere ? FromVsWhere() : null;
    }

    private static string? FromAppPaths(string exe)
    {
        foreach (var hive in new[] { Registry.CurrentUser, Registry.LocalMachine })
        {
            try
            {
                using var key = hive.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\" + exe);
                if (key?.GetValue(null) is string value)
                {
                    var path = Environment.ExpandEnvironmentVariables(value.Trim().Trim('"'));
                    if (File.Exists(path)) return path;
                }
            }
            catch (Exception e) when (e is System.Security.SecurityException or UnauthorizedAccessException or IOException) { }
        }
        return null;
    }

    /// <summary>The newest Visual Studio, asked of the installer's own <c>vswhere.exe</c> (it ships with Visual Studio, in a fixed place).</summary>
    private static string? FromVsWhere()
    {
        var installer = Environment.GetEnvironmentVariable("ProgramFiles(x86)") ?? Environment.GetEnvironmentVariable("ProgramFiles");
        if (installer == null) return null;
        var vswhere = Path.Combine(installer, "Microsoft Visual Studio", "Installer", "vswhere.exe");
        if (!File.Exists(vswhere)) return null;
        try
        {
            var start = new ProcessStartInfo(vswhere) { UseShellExecute = false, RedirectStandardOutput = true, CreateNoWindow = true };
            foreach (var argument in new[] { "-latest", "-products", "*", "-property", "productPath" }) start.ArgumentList.Add(argument);
            using var process = Process.Start(start);
            if (process == null) return null;
            var output = process.StandardOutput.ReadToEndAsync();
            if (!process.WaitForExit(5000))
            {
                try { process.Kill(); } catch (InvalidOperationException) { } // this very process only
                return null;
            }
            var line = output.GetAwaiter().GetResult().Split('\n', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries).FirstOrDefault();
            return line != null && File.Exists(line) ? line : null;
        }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or IOException or InvalidOperationException) { return null; }
    }

    /// <summary>The program a custom command runs in: PowerShell 7 when it is there, else the one every Windows has.</summary>
    public static string Shell()
    {
        if (LauncherDefaults.Candidate("powershell") is { } candidate && Find(candidate) is { } found) return found;
        return Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
    }

    private static readonly Dictionary<string, string> Names = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>The text of an app's button: a known app's own name, else what the program calls itself, else its file name.</summary>
    public static string NameOf(LauncherItem item)
    {
        if (item.Kind is LauncherCommandKind) return item.CommandTitle ?? "";
        if (LauncherDefaults.Candidate(item.AppId) is { } known) return known.Name;
        var path = item.AppPath!;
        lock (Names)
            if (Names.TryGetValue(path, out var cached)) return cached;
        string name;
        try
        {
            var info = FileVersionInfo.GetVersionInfo(path);
            name = new[] { info.FileDescription, info.ProductName }.FirstOrDefault(n => !string.IsNullOrWhiteSpace(n))?.Trim()
                ?? Path.GetFileNameWithoutExtension(path);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException) { name = Path.GetFileNameWithoutExtension(path); }
        lock (Names) Names[path] = name;
        return name;
    }
}
