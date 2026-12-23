using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Model;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.App.Features.SuperDrop;

public sealed partial class SuperDropExchanges
{
    /// <summary>Choose mode (§18.3): what is to be sent, while the person picks a computer on the map; null = not choosing.</summary>
    public IReadOnlyList<string>? Choosing { get; private set; }
    /// <summary>The computer a drag is over now (the node is lit), for the test state.</summary>
    public SuperDropId? DropTarget { get; set; }

    public void BeginChoose(IReadOnlyList<string> paths)
    {
        Choosing = paths;
        SuperDropSeams.Refresh();
        Changed?.Invoke();
    }

    public void EndChoose()
    {
        if (Choosing is null) return;
        Choosing = null;
        SuperDropSeams.Refresh();
        Changed?.Invoke();
    }

    /// <summary>A computer was chosen on the map in choose mode: send and leave the mode. False when not choosing (the map handles the click).</summary>
    public bool NodeClicked(WindowContext window, SuperDropPeerView peer)
    {
        if (Choosing is not { } paths) return false;
        if (!peer.CanSend) { _ = ExplainRefusalAsync(window, peer); return true; }
        EndChoose();
        SuperDropSending.SendPaths(window, peer, paths, "choose");
        return true;
    }

    /// <summary>"Choose a computer to send “Report.pdf”" with Cancel (Esc).</summary>
    public FrameworkElement? ChooseStrip(WindowContext window)
    {
        if (Choosing is not { } paths) return null;
        var names = paths.Select(p => Path.GetFileName(p.TrimEnd('\\', '/'))).ToList();
        var row = new Grid { ColumnSpacing = 12, Padding = new Thickness(16, 10, 16, 10), MaxWidth = 560, HorizontalAlignment = HorizontalAlignment.Center, CornerRadius = new CornerRadius(8) };
        row.Background = SuperDropLook.Brush(window.Root!, "CardBackgroundFillColorDefaultBrush");
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var text = new TextBlock { Text = SuperDropSendText.ChooseStrip(names), VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap };
        AutomationProperties.SetAutomationId(text, "superdrop.choose.strip");
        var cancel = new Button { Content = "Cancel" };
        AutomationProperties.SetAutomationId(cancel, "superdrop.choose-cancel");
        cancel.Click += (_, _) => EndChoose();
        Grid.SetColumn(cancel, 1);
        row.Children.Add(text);
        row.Children.Add(cancel);
        return row;
    }
}
