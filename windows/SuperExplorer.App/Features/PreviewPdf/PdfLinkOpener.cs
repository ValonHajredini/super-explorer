using System.Diagnostics;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.PreviewPdf;

/// <summary>
/// The ONLY way anything in a PDF can make this app open something. It decides by Core's <see cref="PdfLinkPolicy"/> (a URI action
/// whose address is a plain web address — nothing else), hands what passes to the default browser and counts everything else. Under
/// e2e nothing is launched: the address is recorded. A new way to open something from a PDF goes through here, never to
/// <c>Process.Start</c> directly.
/// </summary>
internal static class PdfLinkOpener
{
    public sealed record Blocked(string Kind, string Reason);

    private static readonly object Gate = new();
    private static readonly List<string> OpenedLinks = [];
    private static readonly List<Blocked> BlockedLinks = [];
    private static int blockedCount;

    public static IReadOnlyList<string> Opened { get { lock (Gate) return [.. OpenedLinks]; } }
    public static IReadOnlyList<Blocked> BlockedList { get { lock (Gate) return [.. BlockedLinks.TakeLast(50)]; } }
    public static int BlockedCount { get { lock (Gate) return blockedCount; } }

    /// <summary>The user chose this link (a click, or Enter on it). True when something was handed to the browser.</summary>
    public static bool Activate(WindowContext window, PdfLinkAction action)
    {
        var decision = PdfLinkPolicy.Decide(action);
        if (decision.Url is not { } url)
        {
            lock (Gate)
            {
                blockedCount++;
                BlockedLinks.Add(new Blocked(action.Kind.ToString(), decision.Reason));
            }
            window.Services.Log.Write($"pdf link blocked: {action.Kind} ({decision.Reason})");
            return false;
        }
        lock (Gate) OpenedLinks.Add(url.AbsoluteUri);
        window.Services.Log.Write($"pdf link open {url.AbsoluteUri}");
        if (window.Services.Environment.IsE2E) return true; // a test never starts a browser
        try { Process.Start(new ProcessStartInfo(url.AbsoluteUri) { UseShellExecute = true })?.Dispose(); }
        catch (System.ComponentModel.Win32Exception) { }
        return true;
    }
}
