using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;

namespace SuperExplorer.App.Features.Vanished;

/// <summary>
/// The short line at the bottom of the file area that says a folder was moved or deleted, or followed to its new name. It goes by
/// itself after five seconds, takes no clicks and is announced to a screen reader.
/// </summary>
public sealed class VanishedNotice
{
    public static readonly TimeSpan Lifetime = TimeSpan.FromSeconds(5);

    private readonly Border box;
    private readonly TextBlock text;
    private DispatcherQueueTimer? timer;

    public VanishedNotice()
    {
        text = new TextBlock { TextWrapping = TextWrapping.NoWrap, TextTrimming = TextTrimming.CharacterEllipsis };
        AutomationProperties.SetAutomationId(text, "vanished.notice.text");
        box = new Border
        {
            Child = text, Visibility = Visibility.Collapsed, IsHitTestVisible = false,
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Bottom,
            Margin = new Thickness(240, 0, 24, 20), Padding = new Thickness(16, 8, 16, 8), CornerRadius = new CornerRadius(8),
            BorderThickness = new Thickness(1),
            Background = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["AcrylicBackgroundFillColorDefaultBrush"],
            BorderBrush = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"],
        };
        AutomationProperties.SetAutomationId(box, "vanished.notice");
        AutomationProperties.SetLiveSetting(box, AutomationLiveSetting.Polite);
    }

    public FrameworkElement Element => box;
    /// <summary>Everything said, oldest first (tests).</summary>
    public List<string> Shown { get; } = [];
    /// <summary>What is on screen now; null when nothing is.</summary>
    public string? Current { get; private set; }

    public void Show(string message)
    {
        Shown.Add(message);
        Current = message;
        text.Text = message;
        AutomationProperties.SetName(box, message);
        box.Visibility = Visibility.Visible;
        timer ??= box.DispatcherQueue.CreateTimer();
        timer.Stop();
        timer.Interval = Lifetime;
        timer.IsRepeating = false;
        timer.Tick -= Hide;
        timer.Tick += Hide;
        timer.Start();
        if (FrameworkElementAutomationPeer.FromElement(box) is { } peer)
            peer.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
    }

    private void Hide(DispatcherQueueTimer sender, object args)
    {
        Current = null;
        box.Visibility = Visibility.Collapsed;
    }

    public void Stop() => timer?.Stop();
}
