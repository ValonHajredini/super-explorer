using System.Diagnostics;
using Windows.Win32;

namespace SuperExplorer.Shell;

/// <summary>What the folder handler needs from Windows: the Alt key at launch, and Explorer itself.</summary>
public static class ExplorerLaunch
{
    private const int VkMenu = 0x12;

    /// <summary>Alt is held right now (read when the process starts: the click that started it was a moment ago).</summary>
    public static bool IsAltDown() => (PInvoke.GetAsyncKeyState(VkMenu) & 0x8000) != 0;

    /// <summary>Starts <c>explorer.exe</c> from the Windows folder with <paramref name="target"/> as its one argument (none when null).</summary>
    public static void OpenInExplorer(string? target)
    {
        var windows = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        var start = new ProcessStartInfo(Path.Combine(windows, "explorer.exe")) { UseShellExecute = false };
        if (!string.IsNullOrWhiteSpace(target)) start.ArgumentList.Add(target);
        using var _ = Process.Start(start);
    }
}
