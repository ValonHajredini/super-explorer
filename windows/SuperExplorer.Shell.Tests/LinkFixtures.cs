using System.Diagnostics;

namespace SuperExplorer.Shell.Tests;

internal static class LinkFixtures
{
    /// <summary>A shortcut made by Windows Script Host, as any program would make one.</summary>
    public static string Shortcut(string shortcut, string target)
    {
        dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell")!)!;
        var link = shell.CreateShortcut(shortcut);
        link.TargetPath = target;
        link.Save();
        return shortcut;
    }

    /// <summary>A junction needs no administrator rights (a symbolic link does).</summary>
    public static string Junction(string junction, string target)
    {
        var start = new ProcessStartInfo("cmd.exe", $"/c mklink /J \"{junction}\" \"{target}\"") { CreateNoWindow = true, RedirectStandardOutput = true };
        using var process = Process.Start(start)!;
        process.StandardOutput.ReadToEnd();
        process.WaitForExit();
        Assert.Equal(0, process.ExitCode);
        return junction;
    }
}
