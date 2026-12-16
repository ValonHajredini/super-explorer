using System.Runtime.CompilerServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Features.FileOps;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.DragDrop;

/// <summary>One thing the window was asked to do with dropped files, for the driver's <c>state</c>.</summary>
internal sealed record DropRecord(string Target, string Folder, string Outcome, IReadOnlyList<string> Items, string Keys);

/// <summary>
/// Drag and drop for one window: decides a drop by Explorer's rules (<see cref="DropRules"/>, on the disk through
/// <see cref="FileProbe"/>), carries it out as a transfer, and opens the folder a drag rests on. Everything that can take a drop
/// goes through here, and so does the test seam.
/// </summary>
internal sealed class DropService
{
    private static readonly ConditionalWeakTable<WindowContext, DropService> Services = [];

    public static DropService For(WindowContext window) => Services.GetValue(window, w => new DropService(w));

    private readonly WindowContext window;
    private readonly FileProbe probe = new();
    private readonly object gate = new();
    private readonly List<DropRecord> log = [];
    private readonly SpringLoader spring;
    private DispatcherTimerLike? timer;
    private string? springFolder;
    private Action? springOpen;
    private DropRules.SourceFacts? facts;
    private IReadOnlyList<string>? factsOf;
    private FrameworkElement? lit;
    private Brush? litBackground;
    private bool litHadBackground;

    private DropService(WindowContext window)
    {
        this.window = window;
        var delay = 700;
        if (window.Services.Environment.IsE2E
            && int.TryParse(Environment.GetEnvironmentVariable("SE_SPRING_DELAY_MS"), out var set) && set >= 0) delay = set;
        spring = new SpringLoader(TimeSpan.FromMilliseconds(delay));
    }

    public IReadOnlyList<DropRecord> Log => log;
    public int Springs { get; private set; }
    public string? Hovering => spring.Current;

    /// <summary>Would a drop of <paramref name="paths"/> on <paramref name="folder"/> do anything, and what?</summary>
    public Task<DropDecision> DecideAsync(IReadOnlyList<string> paths, string folder, DropEffects offered, DropKeys keys) =>
        Task.Run(() =>
        {
            DropRules.SourceFacts known;
            lock (gate)
            {
                // a drag asks about every folder it passes: who the items are is looked up once
                if (facts == null || factsOf == null || !factsOf.SequenceEqual(paths, PathUtil.Comparer))
                {
                    facts = new DropRules.SourceFacts(paths, probe);
                    factsOf = paths;
                }
                known = facts;
            }
            var decision = DropRules.Decide(known, folder, offered, keys, probe);
            // Ctrl on the folder the items are in makes copies beside them, as Explorer does; nothing else does anything there
            if (decision is DropDecision.Refused { Why: DropRefusal.AlreadyThere } && keys is { Ctrl: true, Shift: false, Alt: false }
                && DropRules.Choose(offered, keys, crossesDrives: false) is { Mode: DropMode.Copy } copy)
                return new DropDecision.Accepted(known.Paths, copy);
            return decision;
        });

    /// <summary>Does what a decision says: a transfer (progress, Cancel, journal) or shortcuts.</summary>
    public async Task PerformAsync(PaneId pane, string folder, DropDecision.Accepted decision, string target, DropKeys keys)
    {
        Remember(new DropRecord(target, folder, decision.Choice.Mode.ToString().ToLowerInvariant(), decision.Items, KeysText(keys)));
        var ops = FileOpsFeature.For(window);
        if (decision.Choice.Mode == DropMode.Link) await ops.LinkAsync(pane, decision.Items, folder);
        else await ops.TransferAsync(pane, decision.Items, folder, decision.Choice.Mode == DropMode.Move);
    }

    public void Refused(string target, string folder, DropDecision.Refused refusal, DropKeys keys, IReadOnlyList<string> items) =>
        Remember(new DropRecord(target, folder, refusal.Describe(), items, KeysText(keys)));

    private void Remember(DropRecord record)
    {
        log.Add(record);
        if (log.Count > 100) log.RemoveAt(0);
        window.Services.Log.Write($"drop {record.Target} {record.Folder} {record.Outcome} {record.Items.Count} item(s)");
    }

    private static string KeysText(DropKeys keys) =>
        string.Join('+', new[] { keys.Ctrl ? "ctrl" : null, keys.Shift ? "shift" : null, keys.Alt ? "alt" : null }.OfType<string>());

    // MARK: spring-loading

    /// <summary>The drag rests on <paramref name="folder"/> (null: on none). Once it has rested long enough, <paramref name="open"/> runs.</summary>
    public void Hover(string? folder, Action? open)
    {
        springOpen = open;
        springFolder = folder;
        spring.Over(folder, DateTime.UtcNow);
        if (folder == null) { timer?.Stop(); return; }
        timer ??= new DispatcherTimerLike(TimeSpan.FromMilliseconds(60), Tick);
        timer.Start();
    }

    private void Tick()
    {
        if (!spring.Over(springFolder, DateTime.UtcNow)) return;
        var open = springOpen;
        Springs++;
        window.Services.Log.Write($"spring {springFolder}");
        open?.Invoke();
    }

    /// <summary>The drag left, or was dropped: nothing rests anywhere.</summary>
    public void DragEnded()
    {
        Hover(null, null);
        spring.Reset();
        Light(null);
    }

    // MARK: the folder that takes the drop is lit, in the list's own colour

    public void Light(FrameworkElement? target)
    {
        if (ReferenceEquals(target, lit)) return;
        if (lit is Control old)
        {
            if (litHadBackground) old.Background = litBackground;
            else old.ClearValue(Control.BackgroundProperty);
        }
        else if (lit is Border border)
        {
            if (litHadBackground) border.Background = litBackground;
            else border.ClearValue(Border.BackgroundProperty);
        }
        lit = target;
        if (target is Control control)
        {
            litHadBackground = control.ReadLocalValue(Control.BackgroundProperty) != DependencyProperty.UnsetValue;
            litBackground = control.Background;
            control.Background = Highlight();
        }
        else if (target is Border b)
        {
            litHadBackground = b.ReadLocalValue(Border.BackgroundProperty) != DependencyProperty.UnsetValue;
            litBackground = b.Background;
            b.Background = Highlight();
        }
    }

    private static Brush Highlight() =>
        Application.Current.Resources.TryGetValue("SystemControlHighlightListAccentLowBrush", out var found) && found is Brush brush
            ? brush
            : new SolidColorBrush(Microsoft.UI.Colors.LightSkyBlue);

    public string? Lit => lit is { } element ? Microsoft.UI.Xaml.Automation.AutomationProperties.GetAutomationId(element) : null;
}

/// <summary>A repeating timer on the UI thread that lets go of its owner's closure when stopped.</summary>
internal sealed class DispatcherTimerLike
{
    private readonly Microsoft.UI.Xaml.DispatcherTimer timer = new();

    public DispatcherTimerLike(TimeSpan interval, Action tick)
    {
        timer.Interval = interval;
        timer.Tick += (_, _) => tick();
    }

    public void Start() { if (!timer.IsEnabled) timer.Start(); }
    public void Stop() => timer.Stop();
}
