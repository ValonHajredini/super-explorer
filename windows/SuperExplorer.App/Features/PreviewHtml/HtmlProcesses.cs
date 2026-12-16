using System.Diagnostics;
using Microsoft.Web.WebView2.Core;
using Microsoft.UI.Xaml.Controls;

namespace SuperExplorer.App.Features.PreviewHtml;

/// <summary>
/// The process ends with the preview. Letting go of a web view does not by itself stop a page that loops for ever on every browser
/// (measured on WebView2: see windows\README.md), so the renderer processes that draw only this page are noted BEFORE the view is
/// closed and, if one is still there after a short wait, ended by its own id (never by name). Anything added here must never wait
/// for the web view on the UI thread.
/// </summary>
internal static class HtmlProcesses
{
    private static int ended, stubborn, killed;
    private static readonly List<int> EndedPids = [];

    public static object State => new { pagesEnded = Volatile.Read(ref ended), stubborn = Volatile.Read(ref stubborn), killed = Volatile.Read(ref killed), pids = EndedPids.ToArray() };

    public static async Task<int[]> RenderersOfAsync(CoreWebView2? core, string documentPrefix)
    {
        if (core == null) return [];
        try
        {
            var infos = await core.Environment.GetProcessExtendedInfosAsync();
            var ours = new List<int>();
            foreach (var info in infos)
            {
                if (info.ProcessInfo.Kind != CoreWebView2ProcessKind.Renderer) continue;
                var frames = info.AssociatedFrameInfos;
                if (frames.Count > 0 && frames.All(f => f.Source.StartsWith(documentPrefix, StringComparison.OrdinalIgnoreCase)))
                    ours.Add(info.ProcessInfo.ProcessId);
            }
            return [.. ours];
        }
        catch (Exception) { return []; }
    }

    public static async void End(WebView2 web, CoreWebView2? core, string documentPrefix)
    {
        int[] pids = [];
        try
        {
            pids = await RenderersOfAsync(core, documentPrefix);
            web.Close();
        }
        catch (Exception) { }
        Interlocked.Increment(ref ended);
        if (pids.Length == 0) return;
        try
        {
            await Task.Delay(2500);
            foreach (var pid in pids)
            {
                try
                {
                    using var process = Process.GetProcessById(pid);
                    if (process.HasExited || !process.ProcessName.Equals("msedgewebview2", StringComparison.OrdinalIgnoreCase)) continue;
                    Interlocked.Increment(ref stubborn);
                    process.Kill(); // this very process, by its id
                    Interlocked.Increment(ref killed);
                    lock (EndedPids) EndedPids.Add(pid);
                }
                catch (Exception e) when (e is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception) { }
            }
        }
        catch (Exception) { }
    }
}
