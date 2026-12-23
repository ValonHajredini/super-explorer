using Microsoft.UI.Dispatching;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Shell;
using VirtualKey = Windows.System.VirtualKey;

namespace SuperExplorer.App.Features.Navigation;

/// <summary>Back, Forward, Up and the address bar (crumbs, or a field to type a path in). It follows the active pane.</summary>
public sealed partial class NavigationBar : UserControl
{
    private readonly WindowContext window;
    private readonly PathEntryModel entry;
    private string? shown;
    private bool attached;

    private bool IsEditing => EditArea.Visibility == Visibility.Visible;

    public NavigationBar(WindowContext window)
    {
        this.window = window;
        InitializeComponent();
        foreach (var item in window.Registry.ToolbarItems.Items) Trailing.Children.Add(item.Create(window));
        entry = MakeEntryModel();

        Back.Step += () => _ = window.RunAsync("go.back");
        Forward.Step += () => _ = window.RunAsync("go.forward");
        Up.Click += (_, _) => _ = window.RunAsync("go.enclosing");
        Back.History = () => HistoryLines(window.Model.ActivePane.BackItems());
        Forward.History = () => HistoryLines(window.Model.ActivePane.ForwardItems());

        // files dropped on a crumb go into that folder; resting on one opens it
        Features.DragDrop.DropTargets.Attach(window, Crumbs, args =>
        {
            foreach (var at in Features.DragDrop.DropTargets.Under(args, Crumbs))
                if (at is BreadcrumbBarItem item && AutomationProperties.GetAutomationId(item) is { } id && id.StartsWith("crumb:", StringComparison.Ordinal))
                {
                    var path = id["crumb:".Length..];
                    return new Features.DragDrop.DropSite(window.Model.ActivePane.Id, path, id, item,
                        () => _ = window.Model.NavigateAsync(window.Model.ActivePane.Id, path));
                }
            return null;
        });

        Crumbs.LayoutUpdated += IdentifyEllipsis;
        // a crumb's right-click: a terminal in that folder
        Crumbs.RightTapped += (_, args) =>
        {
            var at = args.OriginalSource as DependencyObject;
            while (at != null && at is not BreadcrumbBarItem) at = Microsoft.UI.Xaml.Media.VisualTreeHelper.GetParent(at);
            if (at is not BreadcrumbBarItem item || AutomationProperties.GetAutomationId(item) is not { } id || !id.StartsWith("crumb:", StringComparison.Ordinal)) return;
            var line = new MenuFlyoutItem { Text = "Open terminal here" };
            AutomationProperties.SetAutomationId(line, "crumb.menu:open-terminal");
            line.Click += (_, _) => _ = Features.Terminal.TerminalFeature.Open(window, id["crumb:".Length..], window.Model.ActivePane.Id, newPane: false);
            var menu = new MenuFlyout();
            menu.Items.Add(line);
            menu.ShowAt(item, args.GetPosition(item));
            args.Handled = true;
        };
        Crumbs.ItemClicked += (sender, args) =>
        {
            if (args.Item is not Crumb crumb) return;
            // the folder we are already in: type a path, as Explorer does
            if (PathUtil.Same(crumb.Path, window.Model.ActivePane.Path)) BeginEditing();
            else _ = window.Model.NavigateAsync(window.Model.ActivePane.Id, crumb.Path);
        };
        CrumbArea.Tapped += (_, args) =>
        {
            if (!IsInside<BreadcrumbBarItem>(args.OriginalSource as DependencyObject)) BeginEditing();
        };

        Field.TextChanged += (_, _) =>
        {
            if (IsEditing) entry.TextChanged();
        };
        Field.PreviewKeyDown += OnFieldKey;
        Field.LostFocus += (_, _) => DispatcherQueue.TryEnqueue(() =>
        {
            // a click elsewhere cancels, as Esc does; the keyboard stays where the user put it
            if (IsEditing && XamlRoot != null && !ReferenceEquals(FocusManager.GetFocusedElement(XamlRoot), Field))
                EndEditing(focusPane: false);
        });
        Go.Click += (_, _) => entry.Enter();
        Suggestions.ItemClick += (_, args) =>
        {
            if (args.ClickedItem is FrameworkElement { Tag: string folder }) entry.Pick(folder);
        };
        SizeChanged += (_, e) => Hint.Visibility = e.NewSize.Width >= 560 ? Visibility.Visible : Visibility.Collapsed;

        window.Model.PaneChanged += _ => Follow();
        window.Model.ActivePaneChanged += _ => Follow();
        Loaded += (_, _) => AttachToWindow();
        Follow();
    }

    private void Follow()
    {
        var pane = window.Model.ActivePane;
        Back.IsEnabled = pane.CanGoBack;
        Forward.IsEnabled = pane.CanGoForward;
        Up.IsEnabled = pane.CanGoUp;
        var key = pane.IsSuperDrop ? "\0superdrop:" + pane.Path : pane.Path; // the map is no folder: it shows its own name and symbol
        if (shown != null && PathUtil.Comparer.Equals(shown, key)) return;
        shown = key;
        EndEditing(focusPane: false);
        MapIcon.Visibility = pane.IsSuperDrop ? Visibility.Visible : Visibility.Collapsed;
        FolderIcon.Visibility = pane.IsSuperDrop ? Visibility.Collapsed : Visibility.Visible;
        if (pane.IsSuperDrop)
        {
            Crumbs.ItemsSource = new List<Crumb> { new(pane.Path, "Super Drop") };
            return;
        }
        var crumbs = Crumb.Of(pane.Path).ToList();
        Crumbs.ItemsSource = crumbs;
        _ = NameRootAsync(crumbs);
        _ = ShowFolderIconAsync(pane.Path);
    }

    private async Task ShowFolderIconAsync(string folder)
    {
        var icon = await window.Services.Icons.LoadAsync(folder, isDirectory: true);
        if (shown != null && PathUtil.Comparer.Equals(shown, folder)) FolderIcon.Source = icon;
    }

    /// <summary>"C:" becomes the drive's name ("Local Disk (C:)"), asked off the UI thread: a network drive can take its time.</summary>
    private async Task NameRootAsync(List<Crumb> crumbs)
    {
        if (crumbs.Count == 0) return;
        var root = crumbs[0].Path;
        var name = await Task.Run(() => ShellIcons.DisplayName(root));
        if (name == null || !ReferenceEquals(Crumbs.ItemsSource, crumbs)) return;
        Crumbs.ItemsSource = new List<Crumb>(crumbs) { [0] = crumbs[0] with { Label = name } };
    }

    private IEnumerable<MenuFlyoutItem> HistoryLines(IReadOnlyList<HistoryItem> items)
    {
        var pane = window.Model.ActivePane.Id;
        foreach (var item in items)
        {
            var icon = new ImageIcon();
            var line = new MenuFlyoutItem { Text = PathUtil.Name(item.Path), Icon = icon };
            AutomationProperties.SetAutomationId(line, "history:" + item.Index);
            ToolTipService.SetToolTip(line, item.Path);
            line.Click += (_, _) => _ = window.Model.GoToHistoryAsync(pane, item.Index);
            _ = LoadIconAsync(item.Path, icon);
            yield return line;
        }
    }

    private async Task LoadIconAsync(string folder, ImageIcon icon) =>
        icon.Source = await window.Services.Icons.LoadAsync(folder, isDirectory: true);

    // the bar's own item is what a screen reader (and a test) activates: it gets the crumb's folder as its id
    private void NameCrumb(object sender, RoutedEventArgs e) => Identify(sender as TextBlock);
    private void NameCrumbAgain(FrameworkElement sender, DataContextChangedEventArgs e) => Identify(sender as TextBlock);

    /// <summary>
    /// The bar's own "More" button (the folders that do not fit, shown when the path is long) is not one of our items: it gets an id once it exists.
    /// </summary>
    private void IdentifyEllipsis(object? sender, object e)
    {
        var stack = new Stack<DependencyObject>();
        stack.Push(Crumbs);
        while (stack.Count > 0)
        {
            var at = stack.Pop();
            for (var i = 0; i < VisualTreeHelper.GetChildrenCount(at); i++)
            {
                var child = VisualTreeHelper.GetChild(at, i);
                // the "…" item is the one whose button shows the ellipsis text
                if (child is TextBlock { Name: "PART_EllipsisTextBlock", Visibility: Visibility.Visible })
                {
                    for (var up = VisualTreeHelper.GetParent(child); up != null && up != Crumbs; up = VisualTreeHelper.GetParent(up))
                    {
                        if (up is not BreadcrumbBarItem button) continue;
                        if (AutomationProperties.GetAutomationId(button).Length == 0)
                        {
                            AutomationProperties.SetAutomationId(button, "pathbar.more");
                            AutomationProperties.SetName(button, "More folders");
                        }
                        break;
                    }
                }
                else stack.Push(child);
            }
        }
    }

    private static void Identify(TextBlock? label)
    {
        if (label?.DataContext is not Crumb crumb) return;
        for (var at = VisualTreeHelper.GetParent(label); at != null; at = VisualTreeHelper.GetParent(at))
        {
            if (at is not BreadcrumbBarItem item) continue;
            AutomationProperties.SetAutomationId(item, "crumb:" + crumb.Path);
            AutomationProperties.SetName(item, crumb.Label);
            return;
        }
    }

    // MARK: typing a path

    private PathEntryModel MakeEntryModel()
    {
        var home = window.Services.Environment.Home;
        var model = new PathEntryModel(
            text =>
            {
                var from = window.Model.ActivePane.Path;
                return Task.Run(() => PathInput.Resolve(text, from, home));
            },
            text =>
            {
                var from = window.Model.ActivePane.Path;
                var hidden = window.Model.ActivePane.ShowHidden;
                return Task.Run(() => PathInput.Suggestions(text, from, home, hidden, LogicalNameComparer.Instance));
            },
            cancel => Task.Delay(100, cancel))
        {
            LiveText = () => Field.Text,
            SetText = text =>
            {
                Field.Text = text;
                Field.SelectionStart = text.Length;
            },
        };
        model.ListChanged = ShowSuggestions;
        model.Error = message =>
        {
            Problem.Text = message ?? "";
            if (message != null) window.Services.Log.Write("address: " + message);
            ShowSuggestions();
        };
        model.Resolved = result =>
        {
            var pane = window.Model.ActivePane.Id;
            EndEditing(focusPane: true);
            if (result is PathInput.FolderTarget folder) _ = window.Model.NavigateAsync(pane, folder.Path);
            else if (result is PathInput.FileTarget file) _ = window.Model.RevealAsync(pane, file.Folder, file.Select);
        };
        return model;
    }

    /// <summary>The crumbs give way to a field holding the whole path, selected, so typing or pasting replaces it.</summary>
    public void BeginEditing()
    {
        if (!IsEditing)
        {
            var path = window.Model.ActivePane.Path;
            CrumbArea.Visibility = Visibility.Collapsed;
            EditArea.Visibility = Visibility.Visible;
            Field.Text = path;
            entry.Reset(path);
        }
        // later: a closing menu, or the tap that started this, would take the keyboard back
        DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, () =>
        {
            Field.Focus(FocusState.Programmatic);
            Field.SelectAll();
        });
    }

    private void EndEditing(bool focusPane)
    {
        if (!IsEditing) return;
        entry.Cancel();
        Dropdown.IsOpen = false;
        Problem.Text = "";
        EditArea.Visibility = Visibility.Collapsed;
        CrumbArea.Visibility = Visibility.Visible;
        if (focusPane) window.FocusActivePane?.Invoke();
    }

    private void ShowSuggestions()
    {
        if (!IsEditing) return;
        var items = entry.List?.Items ?? [];
        Suggestions.Items.Clear();
        foreach (var folder in items)
        {
            var row = new TextBlock { Text = PathUtil.Name(folder), Tag = folder, TextTrimming = TextTrimming.CharacterEllipsis };
            AutomationProperties.SetAutomationId(row, "suggestion:" + folder);
            ToolTipService.SetToolTip(row, folder);
            Suggestions.Items.Add(row);
        }
        Suggestions.SelectedIndex = entry.Highlight;
        if (entry.Highlight >= 0) Suggestions.ScrollIntoView(Suggestions.Items[entry.Highlight]);
        Problem.Visibility = Problem.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        Dropdown.XamlRoot = XamlRoot;
        Dropdown.IsOpen = items.Count > 0 || Problem.Text.Length > 0;
    }

    private void OnFieldKey(object sender, KeyRoutedEventArgs e)
    {
        // Alt+Left and friends are not ours
        if (InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Menu).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down)) return;
        switch (e.Key)
        {
            case VirtualKey.Enter:
                entry.Enter();
                e.Handled = true;
                break;
            case VirtualKey.Escape:
                EndEditing(focusPane: true);
                e.Handled = true;
                break;
            case VirtualKey.Down:
                e.Handled = entry.Arrow(1);
                break;
            case VirtualKey.Up:
                e.Handled = entry.Arrow(-1);
                break;
            case VirtualKey.Tab:
                entry.Complete();
                e.Handled = true; // Tab completes or does nothing; it never leaves the field and loses the path
                break;
            case VirtualKey.Right when Field.SelectionLength == 0 && Field.SelectionStart == Field.Text.Length:
                e.Handled = entry.Complete();
                break;
        }
    }

    // MARK: the mouse's side buttons, anywhere in the window

    private void AttachToWindow()
    {
        if (attached || window.Root is not { } root) return;
        attached = true;
        root.AddHandler(PointerPressedEvent, new PointerEventHandler((_, e) =>
        {
            if (e.GetCurrentPoint(root).Properties.PointerUpdateKind
                is PointerUpdateKind.XButton1Pressed or PointerUpdateKind.XButton2Pressed) e.Handled = true;
        }), true);
        // acted on when the button comes up, as browsers do
        root.AddHandler(PointerReleasedEvent, new PointerEventHandler((_, e) =>
        {
            var command = e.GetCurrentPoint(root).Properties.PointerUpdateKind switch
            {
                PointerUpdateKind.XButton1Released => "go.back",
                PointerUpdateKind.XButton2Released => "go.forward",
                _ => null,
            };
            if (command == null) return;
            e.Handled = true;
            _ = window.RunAsync(command);
        }), true);
        // some mouse drivers and keyboards send the browser keys instead
        root.PreviewKeyDown += (_, e) =>
        {
            if (e.Key is not (VirtualKey.GoBack or VirtualKey.GoForward)) return;
            e.Handled = true;
            _ = window.RunAsync(e.Key == VirtualKey.GoBack ? "go.back" : "go.forward");
        };
    }

    private static bool IsInside<T>(DependencyObject? element) where T : DependencyObject
    {
        for (var at = element; at != null; at = VisualTreeHelper.GetParent(at))
            if (at is T) return true;
        return false;
    }
}
