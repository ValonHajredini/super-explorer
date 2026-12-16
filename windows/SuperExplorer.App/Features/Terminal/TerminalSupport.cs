using Microsoft.Web.WebView2.Core;
using Microsoft.Win32;
using SuperExplorer.App.Services;
using SuperExplorer.Core;
using Windows.ApplicationModel.DataTransfer;

namespace SuperExplorer.App.Features.Terminal;

/// <summary>The one browser environment of the terminals: a throwaway user data folder of its own.</summary>
internal static class TerminalWeb
{
    private static Task<CoreWebView2Environment>? created;

    public static Task<CoreWebView2Environment> GetAsync(AppEnvironment environment)
    {
        if (created is { IsFaulted: false, IsCanceled: false }) return created;
        return created = CreateAsync(environment);
    }

    private static async Task<CoreWebView2Environment> CreateAsync(AppEnvironment environment)
    {
        var root = environment.IsE2E ? Path.Combine(environment.UserData, "terminal-web")
            : Path.Combine(Path.GetTempPath(), "SuperExplorer", "terminal-web");
        Sweep(root);
        var folder = Path.Combine(root, Environment.ProcessId.ToString());
        Directory.CreateDirectory(folder);
        AppDomain.CurrentDomain.ProcessExit += (_, _) => Remove(folder);
        var made = await CoreWebView2Environment.CreateWithOptionsAsync(null, folder, new CoreWebView2EnvironmentOptions());
        made.BrowserProcessExited += (_, _) => created = null;
        return made;
    }

    /// <summary>Folders of earlier runs whose process is gone.</summary>
    private static void Sweep(string root)
    {
        try
        {
            if (!Directory.Exists(root)) return;
            foreach (var folder in Directory.EnumerateDirectories(root))
            {
                if (!int.TryParse(Path.GetFileName(folder), out var pid) || pid == Environment.ProcessId) continue;
                try { System.Diagnostics.Process.GetProcessById(pid).Dispose(); continue; }
                catch (ArgumentException) { }
                Remove(folder);
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    private static void Remove(string folder)
    {
        try { Directory.Delete(folder, true); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}

/// <summary>
/// The clipboard as a terminal uses it: files on it paste as their paths, else its text. Under e2e a private file stands in
/// (the developer's clipboard is never read or written).
/// </summary>
internal static class TerminalClipboard
{
    private static string TestFile(AppServices services) => Path.Combine(services.Environment.UserData, "terminal-clipboard.txt");

    public static void Write(AppServices services, string text)
    {
        try
        {
            if (services.Environment.IsE2E)
            {
                services.Clipboard.Clear();
                File.WriteAllText(TestFile(services), text);
                return;
            }
            var package = new DataPackage();
            package.SetText(text);
            Clipboard.SetContent(package);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.Runtime.InteropServices.COMException)
        {
            services.Log.Write($"terminal copy failed: {e.Message}");
        }
    }

    public static async Task<(IReadOnlyList<string> Files, string Text)> ReadAsync(AppServices services)
    {
        try
        {
            if (services.Clipboard.Read() is { Paths.Count: > 0 } files) return (files.Paths, "");
            if (services.Environment.IsE2E)
                return ([], File.Exists(TestFile(services)) ? File.ReadAllText(TestFile(services)) : "");
            var content = Clipboard.GetContent();
            return ([], content.Contains(StandardDataFormats.Text) ? await content.GetTextAsync() : "");
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.Runtime.InteropServices.COMException)
        {
            services.Log.Write($"terminal paste failed: {e.Message}");
            return ([], "");
        }
    }
}

/// <summary>The WSL distributions registered for this user.</summary>
internal static class WslDistributions
{
    public static IReadOnlyList<string> Installed()
    {
        try
        {
            using var lxss = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Lxss");
            if (lxss == null) return [];
            var names = new List<string>();
            foreach (var id in lxss.GetSubKeyNames())
            {
                using var key = lxss.OpenSubKey(id);
                if (key?.GetValue("DistributionName") is string { Length: > 0 } name) names.Add(name);
            }
            return names.Order(StringComparer.OrdinalIgnoreCase).ToList();
        }
        catch (Exception e) when (e is System.Security.SecurityException or UnauthorizedAccessException or IOException) { return []; }
    }
}
