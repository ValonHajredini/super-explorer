using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.System;
using Windows.UI.Core;

namespace SuperExplorer.App.Features.FileOps;

/// <summary>
/// The text box over a name. It opens with the name selected up to the extension; Enter or a click elsewhere renames, Escape does
/// not, Tab and Shift+Tab rename and go on to the next / previous item.
/// </summary>
public sealed class InlineRename
{
    private readonly FileOpsService service;
    private readonly WindowContext window;
    private readonly PaneId pane;
    private readonly IRenameableView view;
    private readonly TextBox box;
    private bool over;

    private InlineRename(FileOpsService service, WindowContext window, PaneId pane, IRenameableView view, FileEntry entry)
    {
        this.service = service;
        this.window = window;
        this.pane = pane;
        this.view = view;
        Entry = entry;
        box = new TextBox
        {
            Text = entry.Name, MinHeight = 0, Height = 26, Padding = new Thickness(6, 2, 6, 2), IsSpellCheckEnabled = false,
        };
        AutomationProperties.SetAutomationId(box, "rename.box");
        AutomationProperties.SetName(box, "Name");
    }

    public FileEntry Entry { get; }
    public string Text => box.Text;
    public int SelectionStart => box.SelectionStart;
    public int SelectionLength => box.SelectionLength;

    /// <summary>The rename under way, if any.</summary>
    public static InlineRename? Current { get; private set; }

    /// <summary>False when the view cannot show the item (yet).</summary>
    public static bool Begin(FileOpsService service, WindowContext window, PaneId pane, IRenameableView view, FileEntry entry)
    {
        if (Current is { } running)
        {
            if (running.view == view && PathUtil.Comparer.Equals(running.Entry.Path, entry.Path)) return true;
            _ = running.EndAsync(commit: true, step: 0, refocus: false);
        }
        if (view.LocateName(entry.Path) is not { } where) return false;
        var rename = Current = new InlineRename(service, window, pane, view, entry);
        rename.Open(where);
        return true;
    }

    private void Open(Windows.Foundation.Rect where)
    {
        view.RenameLayer.Children.Add(box);
        Place(where);
        box.PreviewKeyDown += OnKey;
        box.LostFocus += OnLostFocus;
        view.Scrolled += OnScrolled;
        box.Loaded += (_, _) =>
        {
            if (over) return;
            box.Focus(FocusState.Programmatic);
            box.Select(0, FileOpNames.BaseNameLength(Entry.Name, Entry.IsDirectory));
        };
    }

    private void Place(Windows.Foundation.Rect where)
    {
        Canvas.SetTop(box, where.Y + (where.Height - box.Height) / 2);
        if (view.NamesAreCentred)
        {
            var layer = Math.Max(120, view.RenameLayer.ActualWidth);
            box.Width = Math.Min(layer, Math.Max(160, where.Width + 40));
            box.TextAlignment = TextAlignment.Center;
            Canvas.SetLeft(box, Math.Clamp(where.X + where.Width / 2 - box.Width / 2, 0, layer - box.Width));
            return;
        }
        Canvas.SetLeft(box, Math.Max(0, where.X - 7));
        var room = Math.Max(120, view.RenameLayer.ActualWidth - where.X);
        box.MinWidth = Math.Min(room, Math.Max(160, where.Width + 40));
        box.MaxWidth = room;
    }

    private void OnScrolled()
    {
        if (view.NameRect(Entry.Path) is { } where) Place(where);
        else _ = EndAsync(commit: true, step: 0, refocus: false);
    }

    private void OnKey(object sender, KeyRoutedEventArgs args)
    {
        var shift = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift)
            .HasFlag(CoreVirtualKeyStates.Down);
        switch (args.Key)
        {
            case VirtualKey.Enter:
                args.Handled = true;
                _ = EndAsync(commit: true, step: 0, refocus: true);
                break;
            case VirtualKey.Escape:
                args.Handled = true;
                _ = EndAsync(commit: false, step: 0, refocus: true);
                break;
            case VirtualKey.Tab:
                args.Handled = true;
                _ = EndAsync(commit: true, step: shift ? -1 : 1, refocus: true);
                break;
        }
    }

    private void OnLostFocus(object sender, RoutedEventArgs args)
    {
        // the box's own context menu takes the focus too
        if (box.ContextFlyout?.IsOpen == true || box.SelectionFlyout?.IsOpen == true) return;
        if (box.XamlRoot != null && FocusManager.GetFocusedElement(box.XamlRoot) is MenuFlyoutPresenter or MenuFlyoutItem or AppBarButton
            or Microsoft.UI.Xaml.Controls.Primitives.Popup) return;
        _ = EndAsync(commit: true, step: 0, refocus: false);
    }

    /// <summary>Takes the box away, then renames (if asked to).</summary>
    public async Task EndAsync(bool commit, int step, bool refocus)
    {
        if (over) return;
        over = true;
        if (Current == this) Current = null;
        var typed = box.Text;
        window.Services.Log.Write($"rename box closed: \"{typed}\" commit={commit} step={step} refocus={refocus}");
        var next = step == 0 ? null : view.Neighbour(Entry.Path, step);
        box.LostFocus -= OnLostFocus;
        view.Scrolled -= OnScrolled;
        if (refocus) view.FocusItem(Entry.Path); // first: the keyboard must not fall to the menu bar with the box
        view.RenameLayer.Children.Remove(box);
        if (commit) await service.RenameAsync(window, pane, Entry, typed, refocus);
        if (next != null) await service.BeginRenameAsync(window, pane, next.Path);
    }
}
