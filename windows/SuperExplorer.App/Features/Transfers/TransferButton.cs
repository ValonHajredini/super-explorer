using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Model;

namespace SuperExplorer.App.Features.Transfers;

/// <summary>
/// The toolbar's ring, there only while a transfer is shown, and the list it opens: a row per transfer with its title, bar, line,
/// current file and Cancel. The list never opens by itself (it would take the keyboard from the files).
/// </summary>
internal sealed class TransferButton
{
    private sealed record Row(FrameworkElement Root, TextBlock Title, ProgressBar Bar, TextBlock Line, TextBlock Current, Button Cancel, StackPanel Actions);

    private readonly TransferCenter center;
    private readonly ProgressRing ring = new() { Width = 18, Height = 18, MinWidth = 0, MinHeight = 0, Minimum = 0, Maximum = 1 };
    private readonly StackPanel questionList = new() { Spacing = 10 };
    private readonly StackPanel list = new() { Spacing = 14 };
    private readonly Dictionary<string, (int Version, FrameworkElement Element)> questionElements = [];
    private readonly FontIcon questionIcon = new() { Glyph = "\uE897", FontSize = 16 };
    private readonly FontIcon doneIcon = new() { Glyph = "\uE73E", FontSize = 16 }; // everything is over: a tick, never an empty box
    private readonly Dictionary<int, Row> rows = [];
    private readonly Flyout flyout;
    private bool open;

    public Button Element { get; }

    public TransferButton(TransferCenter center, WindowContext window)
    {
        this.center = center;
        flyout = new Flyout { Content = new StackPanel { Width = 320, Spacing = 14, Children = { questionList, list } } };
        flyout.Opened += (_, _) => open = true;
        flyout.Closed += (_, _) => open = false;
        Element = new Button
        {
            Width = 36, Height = 32, Padding = new Thickness(0), IsTabStop = false, Content = ring, Flyout = flyout,
            Visibility = Visibility.Collapsed,
        };
        AutomationProperties.SetAutomationId(Element, "toolbar.transfers");
        center.Changed += Show;
        window.WhenClosed(() => center.Changed -= Show);
        Show();
    }

    public void Open()
    {
        if (Element.Visibility == Visibility.Visible) flyout.ShowAt(Element);
    }

    /// <summary>What the ring shows, for the tests.</summary>
    public object State => new
    {
        visible = Element.Visibility == Visibility.Visible, indeterminate = ring.IsIndeterminate,
        value = ring.IsIndeterminate ? (double?)null : ring.Value, open,
        question = ReferenceEquals(Element.Content, questionIcon), questions = questionElements.Keys.ToList(),
    };

    private void Show()
    {
        var shown = center.Visible;
        var externals = center.Externals;
        var questions = center.Questions;
        var anything = shown.Count + externals.Count + questions.Count > 0;
        Element.Visibility = anything ? Visibility.Visible : Visibility.Collapsed;
        if (!anything)
        {
            ring.IsActive = false;
            flyout.Hide();
            rows.Clear();
            list.Children.Clear();
            questionElements.Clear();
            questionList.Children.Clear();
            return;
        }
        ShowQuestions(questions);
        var working = center.IsWorking;
        // only a question to answer: the button looks like one
        Element.Content = working ? ring : shown.Count + externals.Count == 0 ? questionIcon : doneIcon;
        var count = shown.Count + externals.Count;
        var name = count == 1 ? (shown.Count == 1 ? shown[0].Title : externals[0].State.Title)
            : count == 0 ? (questions.Count == 1 ? "A question is waiting" : $"{questions.Count} questions are waiting") : $"{count} transfers";
        if (AutomationProperties.GetName(Element) != name)
        {
            AutomationProperties.SetName(Element, name);
            ToolTipService.SetToolTip(Element, name);
        }
        var fraction = center.RingFraction;
        ring.IsIndeterminate = fraction == null;
        ring.IsActive = working;
        if (fraction != null) ring.Value = fraction.Value;

        var ids = shown.Select(t => t.Id).Concat(externals.Select(e => e.Id)).ToHashSet();
        foreach (var gone in rows.Keys.Where(id => !ids.Contains(id)).ToList())
        {
            list.Children.Remove(rows[gone].Root);
            rows.Remove(gone);
        }
        for (var i = 0; i < shown.Count; i++)
        {
            var transfer = shown[i];
            if (!rows.TryGetValue(transfer.Id, out var row))
            {
                row = rows[transfer.Id] = Make(transfer.Id);
                list.Children.Add(row.Root);
            }
            Fill(row, transfer, i);
        }
        for (var i = 0; i < externals.Count; i++)
        {
            var external = externals[i];
            if (!rows.TryGetValue(external.Id, out var row))
            {
                row = rows[external.Id] = Make(external.Id);
                list.Children.Add(row.Root);
            }
            Fill(row, external, shown.Count + i);
        }
    }

    private void ShowQuestions(IReadOnlyList<TransferQuestion> questions)
    {
        foreach (var gone in questionElements.Keys.Where(k => questions.All(q => q.Key != k)).ToList())
        {
            questionList.Children.Remove(questionElements[gone].Element);
            questionElements.Remove(gone);
        }
        foreach (var question in questions)
        {
            if (questionElements.TryGetValue(question.Key, out var have))
            {
                if (have.Version == question.Version) continue;
                questionList.Children.Remove(have.Element);
            }
            var element = question.Make();
            AutomationProperties.SetAutomationId(element, "transfers.question:" + question.Key);
            questionElements[question.Key] = (question.Version, element);
            questionList.Children.Add(element);
        }
    }

    private Row Make(int id)
    {
        TextBlock Text(string style, bool secondary = false) => new()
        {
            Style = (Style)Application.Current.Resources[style], TextTrimming = TextTrimming.CharacterEllipsis,
            TextWrapping = TextWrapping.NoWrap, Opacity = secondary ? 0.7 : 1,
        };
        var title = Text("BodyStrongTextBlockStyle");
        var line = Text("CaptionTextBlockStyle", secondary: true);
        var current = Text("CaptionTextBlockStyle", secondary: true);
        var bar = new ProgressBar { Minimum = 0, Maximum = 1, Margin = new Thickness(0, 6, 0, 6) };
        var cancel = new Button
        {
            Content = new FontIcon { Glyph = "", FontSize = 12 }, Width = 32, Height = 32, Padding = new Thickness(0),
            VerticalAlignment = VerticalAlignment.Top,
        };
        cancel.Click += (_, _) => center.Cancel(id);
        ToolTipService.SetToolTip(cancel, "Cancel");

        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Margin = new Thickness(0, 6, 0, 0), Visibility = Visibility.Collapsed };
        var texts = new StackPanel();
        foreach (var child in (FrameworkElement[])[title, bar, line, current, actions]) texts.Children.Add(child);
        var root = new Grid { ColumnSpacing = 10 };
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(cancel, 1);
        root.Children.Add(texts);
        root.Children.Add(cancel);
        return new Row(root, title, bar, line, current, cancel, actions);
    }

    private static void Fill(Row row, Transfer transfer, int index)
    {
        row.Title.Text = transfer.Title;
        row.Line.Text = transfer.Line;
        // the line keeps its height while there is no file, so the row does not jump
        row.Current.Text = transfer.Snapshot.CurrentName.Length == 0 ? " " : transfer.Snapshot.CurrentName;
        row.Bar.IsIndeterminate = !transfer.Snapshot.IsWaiting && transfer.Fraction == null;
        row.Bar.Value = transfer.Snapshot.IsWaiting ? 0 : transfer.Fraction ?? 0;
        row.Cancel.Visibility = Visibility.Visible;
        row.Cancel.IsEnabled = !transfer.IsCancelling;
        AutomationProperties.SetName(row.Cancel, "Cancel " + transfer.Title);
        // by place in the list
        AutomationProperties.SetAutomationId(row.Title, "transfers.title:" + index);
        AutomationProperties.SetAutomationId(row.Line, "transfers.line:" + index);
        AutomationProperties.SetAutomationId(row.Current, "transfers.current:" + index);
        AutomationProperties.SetAutomationId(row.Cancel, "transfers.cancel:" + index);
    }

    private void Fill(Row row, ExternalTransfer external, int index)
    {
        var state = external.State;
        row.Title.Text = state.Title;
        row.Line.Text = external.IsCancelling ? "Cancelling…" : state.Line.Length == 0 ? " " : state.Line;
        row.Current.Text = state.Current.Length == 0 ? " " : state.Current;
        var running = external.Phase == ExternalPhase.Running;
        // a row that stays has nothing to measure
        row.Bar.Visibility = running ? Visibility.Visible : Visibility.Collapsed;
        row.Bar.IsIndeterminate = running && !state.Waiting && state.Fraction == null;
        row.Bar.Value = state.Waiting ? 0 : state.Fraction ?? 0;
        row.Cancel.Visibility = external.CanCancel || external.IsCancelling ? Visibility.Visible : Visibility.Collapsed;
        row.Cancel.IsEnabled = external.CanCancel;
        AutomationProperties.SetName(row.Cancel, "Cancel " + state.Title);
        AutomationProperties.SetAutomationId(row.Title, "transfers.title:" + index);
        AutomationProperties.SetAutomationId(row.Line, "transfers.line:" + index);
        AutomationProperties.SetAutomationId(row.Current, "transfers.current:" + index);
        AutomationProperties.SetAutomationId(row.Cancel, "transfers.cancel:" + index);
        row.Actions.Visibility = state.Actions.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        // the buttons are made again only when their words change: a press must not meet a button that is being replaced by progress
        var words = string.Join("\n", state.Actions.Select(x => x.Label));
        if (row.Actions.Tag as string != words)
        {
            row.Actions.Tag = words;
            row.Actions.Children.Clear();
            foreach (var action in state.Actions)
            {
                var button = new Button { Content = action.Label, Padding = new Thickness(10, 3, 10, 3) };
                button.Click += (sender, _) => ((ExternalAction)((Button)sender).Tag).Run();
                AutomationProperties.SetAutomationId(button, $"transfers.action:{index}:{action.Label}");
                row.Actions.Children.Add(button);
            }
        }
        for (var i = 0; i < state.Actions.Count; i++)
            if (row.Actions.Children[i] is Button pressed)
            {
                pressed.Tag = state.Actions[i]; // what it runs now
                AutomationProperties.SetAutomationId(pressed, $"transfers.action:{index}:{state.Actions[i].Label}");
            }
    }
}
