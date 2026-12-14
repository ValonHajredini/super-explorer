using System.Diagnostics;
using Microsoft.UI.Dispatching;
using SuperExplorer.App.Services;

namespace SuperExplorer.App.Features.DetailsList;

/// <summary>
/// Under test only: notes in the log every time the UI thread did not answer for more than <see cref="Budget"/> ms, so the
/// big-folder benchmark reads stalls from the app itself instead of guessing them from outside.
/// </summary>
public static class StallMonitor
{
    private const int Budget = 50;
    private static bool started;

    public static void Start(DispatcherQueue queue, AppLog log)
    {
        if (started) return;
        started = true;
        new Thread(() =>
        {
            var answered = new ManualResetEventSlim();
            var clock = new Stopwatch();
            while (true)
            {
                answered.Reset();
                clock.Restart();
                if (!queue.TryEnqueue(answered.Set)) return; // the window is gone
                if (!answered.Wait(TimeSpan.FromSeconds(60))) return;
                if (clock.ElapsedMilliseconds > Budget) log.Write($"stall {clock.ElapsedMilliseconds}");
                Thread.Sleep(10);
            }
        }) { IsBackground = true, Name = "SuperExplorer stall monitor" }.Start();
    }
}
