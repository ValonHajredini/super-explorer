using System.Runtime.CompilerServices;
using System.Text.Json;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Favorites;
using SuperExplorer.App.Features.FileOps;
using SuperExplorer.App.Model;
using SuperExplorer.App.Services;
using SuperExplorer.Core;
using SuperExplorer.Shell.ContextMenu;
using Windows.ApplicationModel.DataTransfer;
using Windows.System;
using Windows.UI.Core;

namespace SuperExplorer.App.Features.ContextMenu;

/// <summary>
/// The right-click menu: which lines a right-click gets, the helper process that shows them with Windows' own
/// (<see cref="MenuHost"/>), and what happens with the chosen one. A helper that hangs or dies is ended and replaced, and the
/// menu comes up with the app's lines only.
/// </summary>
internal static class ContextMenus
{
    /// <summary>How long Windows and other programs' extensions get to fill the menu.</summary>
    private static readonly TimeSpan ShellPatience = TimeSpan.FromSeconds(5);
    private static readonly TimeSpan AppPatience = TimeSpan.FromSeconds(8);

    private static MenuHostClient? client;
    /// <summary>The window whose menu was shown last: a Windows line that fails is told there.</summary>
    private static WindowContext? shownFor;
    private static readonly ConditionalWeakTable<WindowContext, Window> windows = [];

    /// <summary>What one window's right-clicks have come to (the driver's <c>state</c> shows it).</summary>
    private sealed class Window
    {
        public int Built, Ticket, Fallbacks;
        public bool Open, Busy;
        public Request? Current;
        public HostReply? Reply;
        public object? Chosen;
        public string? CopiedText, NextFault;
    }

    /// <summary>A menu that was asked for, and what it was asked about: a chosen line acts on that and nothing else.</summary>
    private sealed record Request(PaneId Pane, MenuRequest Menu, IReadOnlyList<SidebarAction>? SidebarActions = null);

    private static Window Of(WindowContext window) => windows.GetValue(window, _ => new Window());

    private static MenuHostClient Client(AppServices services)
    {
        if (client != null) return client;
        client = new MenuHostClient(Environment.ProcessPath!, services.Environment.IsE2E);
        client.LateReply += reply =>
        {
            services.Log.Write($"context menu: {reply.Verb ?? reply.Kind} {reply.Error}");
            if (reply.Error is { } error && shownFor is { Root: { } root } window)
                root.DispatcherQueue.TryEnqueue(() => _ = window.TellAsync("That didn’t work.", error));
        };
        return client;
    }

    // MARK: the right-click

    /// <summary>Listens for right-clicks (and the menu key) over a tab's panes.</summary>
    public static void Attach(Panel panes, WindowContext window)
    {
        var helper = Client(window.Services);
        _ = Task.Run(helper.Warm);
        panes.ContextRequested += (sender, args) =>
        {
            if (args.Handled || Source(panes, args.OriginalSource as DependencyObject) is not { } found) return;
            args.Handled = true;
            var pointed = args.TryGetPosition(panes, out _);
            _ = RightClickAsync(window, found.Path, pointed, found.Element);
        };
    }

    /// <summary>The entry under the pointer (null = empty space), or nothing when this is not a file view's to answer.</summary>
    private static (string? Path, FrameworkElement Element)? Source(Panel panes, DependencyObject? source)
    {
        var first = source as FrameworkElement;
        for (var at = source; at != null && !ReferenceEquals(at, panes); at = VisualTreeHelper.GetParent(at))
        {
            if (at is TextBox) return null;
            if (at is not FrameworkElement element) continue;
            if (element.Name == "HeaderHost") return null; // the column header has a menu of its own
            var id = AutomationProperties.GetAutomationId(element);
            if (id.StartsWith("entry:", StringComparison.Ordinal)) return (id["entry:".Length..], element);
            if (element.Tag is ItemMenuTarget target && target.Path() is { } targeted) return (targeted, element);
        }
        return first == null ? null : (null, first);
    }

    internal static async Task RightClickAsync(WindowContext window, string? path, bool pointed, FrameworkElement element)
    {
        var pane = window.Model.ActivePane.Id;
        if (window.Model.Entries(pane).State != LoadState.Loaded || window.Model.State.Pane(pane) is not { } state) return;
        // one of several selected keeps them all; anything else becomes the selection; empty space clears it
        if (path == null)
        {
            if (pointed) window.Model.SetSelection(pane, []);
        }
        else if (!state.Selection.Contains(path, PathUtil.Comparer)) window.Model.SetSelection(pane, [path]);

        if (Describe(window, pane, show: true) is not { } request) return;
        var (x, y) = ScreenPoint(window, element, pointed);
        var shift = pointed && InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down);
        await ShowAsync(window, request with { Menu = request.Menu with { X = x, Y = y, Extended = shift } });
    }

    private static (int, int) ScreenPoint(WindowContext window, FrameworkElement element, bool pointed)
    {
        if (pointed || window.Host is not { } host) return MenuScreen.Pointer();
        var corner = element.TransformToVisual(null).TransformPoint(new Windows.Foundation.Point(8, element.ActualHeight));
        var scale = element.XamlRoot?.RasterizationScale ?? 1;
        return MenuScreen.FromClient(host.Handle, (int)(corner.X * scale), (int)(corner.Y * scale));
    }

    // MARK: which lines

    private static Request? Describe(WindowContext window, PaneId pane, bool show)
    {
        if (window.Model.State.Pane(pane) is not { } state) return null;
        var paths = window.CommandContext(pane).Selection.Select(e => e.Path).ToList();
        var background = paths.Count == 0;
        var shell = ContextMenuRules.ShellCanName(background ? [state.Path] : paths);
        return new Request(pane, new MenuRequest
        {
            Background = background,
            Folder = state.Path,
            Paths = paths,
            Shell = shell,
            Lines = Lines(window, pane, background, shell),
            Show = show,
            Dark = window.Root?.ActualTheme == ElementTheme.Dark,
            AppWindow = window.Host?.Handle ?? 0,
        });
    }

    private static List<MenuLine> Lines(WindowContext window, PaneId pane, bool background, bool shell)
    {
        var context = window.CommandContext(pane);
        var target = background ? MenuTarget.Background : MenuTarget.Items;
        var lines = new Dictionary<string, (ContextMenuContribution From, MenuLine Line)>();
        foreach (var c in window.Registry.ContextMenuItems.Items)
        {
            if (c.Target != target || (c.OnlyWithoutShell && shell) || c.When?.Invoke(context) == false) continue;
            if (Line(window, context, c) is { } line) lines[c.Id] = (c, line);
        }
        return ContextMenuLayout
            .Arrange(lines.Values.Select(l => new ContextMenuSlot(l.From.Id, l.From.Group, l.From.Order)))
            .Select(id => id == null ? MenuLine.Separator : lines[id].Line)
            .ToList();
    }

    private static MenuLine? Line(WindowContext window, CommandContext context, ContextMenuContribution c)
    {
        if (c.Submenu != null)
        {
            var children = c.Submenu(context).Select(id => CommandLine(window, context, id, id, null, keepDisabled: true, submenu: true))
                .OfType<MenuLine>().ToList();
            return children.Count == 0 ? null : new MenuLine(c.Id, c.Title ?? c.Id) { Children = children };
        }
        if (c.Command == null) return new MenuLine(c.Id, c.Title ?? c.Id);
        return CommandLine(window, context, c.Id, c.Command, c.Title, c.KeepDisabled) is { } line
            ? line with { IsDefault = c.IsDefault }
            : null;
    }

    private static MenuLine? CommandLine(WindowContext window, CommandContext context, string id, string commandId, string? title,
        bool keepDisabled, bool submenu = false)
    {
        if (window.Registry.Commands[commandId] is not { } command) return null;
        // a line of a submenu can change its words and be left out, as in the menu bar (Super Drop's list of computers)
        if (submenu && command.MenuHidden?.Invoke(context) == true) return null;
        var enabled = command.IsEnabled(context);
        if (!enabled && !keepDisabled) return null;
        return new MenuLine(id, title ?? (submenu ? command.MenuTitle?.Invoke(context) : null) ?? command.Title, enabled, command.Checked?.Invoke(context) ?? false);
    }

    // MARK: showing

    /// <summary>Builds the menu in the helper (and shows it, if asked), then does what was chosen.</summary>
    private static async Task ShowAsync(WindowContext window, Request request)
    {
        var state = Of(window);
        var ticket = ++state.Ticket;
        var helper = Client(window.Services);
        state.Current = request;
        state.Reply = null;
        state.Chosen = null;
        state.Open = false;
        state.Busy = true;

        var fault = state.NextFault;
        state.NextFault = null;
        var exchange = helper.Send("menu", request.Menu with { Fault = fault });
        var built = await WithinAsync(exchange.First, request.Menu.Shell ? ShellPatience : AppPatience);
        if (ticket != state.Ticket) return; // another right-click has taken over
        if (built is not { Type: "built" })
        {
            window.Services.Log.Write("context menu: the helper did not answer; started anew, without Windows' part");
            helper.Restart();
            state.Fallbacks++;
            // the lines Windows' part would have brought (Cut, Properties…) come from the app now
            request = request with
            {
                Menu = request.Menu with
                {
                    Shell = false,
                    Lines = request.SidebarActions != null
                        ? request.Menu.Lines
                        : Lines(window, request.Pane, request.Menu.Background, shell: false),
                },
            };
            state.Current = request;
            exchange = helper.Send("menu", request.Menu);
            built = await WithinAsync(exchange.First, AppPatience);
            if (ticket != state.Ticket) return;
        }
        state.Busy = false;
        if (built is not { Type: "built" })
        {
            helper.Restart();
            await window.TellAsync("The menu couldn’t be shown.", "Its helper process didn’t answer.");
            return;
        }
        state.Reply = built;
        state.Built++;
        if (!request.Menu.Show) return;

        state.Open = true;
        shownFor = window;
        var chosen = await exchange.Second; // as long as the menu is up
        if (ticket != state.Ticket) return;
        state.Open = false;
        if (chosen != null) await RunAsync(window, request, chosen);
    }

    private static async Task<HostReply?> WithinAsync(Task<HostReply?> reply, TimeSpan patience) =>
        await Task.WhenAny(reply, Task.Delay(patience)) == reply ? await reply : null;

    // MARK: the chosen line

    private static async Task RunAsync(WindowContext window, Request request, HostReply chosen)
    {
        Of(window).Chosen = new { kind = chosen.Kind, id = chosen.Id, verb = chosen.Verb };
        if (chosen.Kind is not ("app" or "verb")) return; // the helper runs the rest itself

        if (request.SidebarActions != null)
        {
            await RunSidebarAsync(window, request, chosen);
            return;
        }
        // only on what was right-clicked: the folder or the selection may have changed while the menu was up
        if (window.Model.State.Pane(request.Pane) is not { } pane || !PathUtil.Same(pane.Path, request.Menu.Folder)) return;
        if (!Selects(window, request))
        {
            window.Model.SetSelection(request.Pane, request.Menu.Paths);
            if (!Selects(window, request)) return; // some of them are gone
        }

        if (chosen.Kind == "app")
        {
            if (CommandOf(window, request, chosen.Id!) is { } command) await window.RunAsync(command, request.Pane);
            return;
        }
        switch (chosen.Verb!.ToLowerInvariant())
        {
            case "cut": await window.RunAsync("edit.cut", request.Pane); break;
            case "copy": await window.RunAsync("edit.copy", request.Pane); break;
            // Paste on a folder's own line pastes into that folder
            case "paste" when request.Menu.Paths is [var folder]: await FileOpsFeature.For(window).PasteAsync(request.Pane, folder); break;
            case "delete": await window.RunAsync(chosen.Shift ? "file.delete-permanently" : "file.delete", request.Pane); break;
            case "rename": await window.RunAsync("file.rename", request.Pane); break;
            case "properties": await window.RunAsync("file.properties", request.Pane); break;
        }
    }

    private static bool Selects(WindowContext window, Request request) =>
        window.Model.State.Pane(request.Pane) is { } pane
        && pane.Selection.ToHashSet(PathUtil.Comparer).SetEquals(request.Menu.Paths);

    /// <summary>The command behind a line: a contribution's, or (in a submenu) the line's own id.</summary>
    private static string? CommandOf(WindowContext window, Request request, string id)
    {
        var target = request.Menu.Background ? MenuTarget.Background : MenuTarget.Items;
        var contribution = window.Registry.ContextMenuItems.Items.FirstOrDefault(c => c.Id == id && c.Target == target);
        return contribution != null ? contribution.Command : window.Registry.Commands[id]?.Id;
    }

    // MARK: the sidebar

    /// <summary>The lines this feature adds to a sidebar row's menu.</summary>
    public static IReadOnlyList<SidebarAction> SidebarLines(WindowContext window, SidebarItem item)
    {
        if (item.IsDimmed || item.Activate != null) return [];
        return
        [
            new SidebarAction("copy-as-path", "Copy as path", () => CopyPathsAsync(window, [item.Path])),
            new SidebarAction("properties", "Properties", () => PropertiesAsync(window, [item.Path])),
            new SidebarAction("windows-menu", "Windows menu…", () => ShowSidebarAsync(window, item, show: true)),
        ];
    }

    /// <summary>Windows' own menu for a sidebar row's folder, with the row's lines on top.</summary>
    private static Task ShowSidebarAsync(WindowContext window, SidebarItem item, bool show)
    {
        var (x, y) = MenuScreen.Pointer();
        var lines = new List<MenuLine>
        {
            new("sidebar:open", "Open", IsDefault: true),
            new("sidebar:open-in-new-tab", "Open in new tab"),
            new("sidebar:open-in-new-window", "Open in new window"),
            MenuLine.Separator,
        };
        lines.AddRange(item.Menu.Select(a => new MenuLine("sidebar:" + a.Id, a.Title)));
        lines.Add(new MenuLine("sidebar:copy-as-path", "Copy as path"));
        return ShowAsync(window, new Request(window.Model.ActivePane.Id, new MenuRequest
        {
            Sidebar = true,
            Folder = PathUtil.Parent(item.Path),
            Paths = [item.Path],
            Shell = ContextMenuRules.ShellCanName([item.Path]),
            Lines = lines,
            Show = show,
            X = x,
            Y = y,
            Dark = window.Root?.ActualTheme == ElementTheme.Dark,
            AppWindow = window.Host?.Handle ?? 0,
        }, item.Menu));
    }

    private static async Task RunSidebarAsync(WindowContext window, Request request, HostReply chosen)
    {
        var path = request.Menu.Paths[0];
        if (chosen.Kind == "verb")
        {
            var verb = chosen.Verb!.ToLowerInvariant();
            if (verb == "properties") await PropertiesAsync(window, [path]);
            else if (verb is "cut" or "copy")
            {
                try { window.Services.Clipboard.Write(new ClipboardFiles([path], verb == "cut")); }
                catch (IOException error) { await window.TellAsync("The folder couldn’t be copied.", error.Message); }
                FileOpsFeature.For(window).Look();
            }
            return;
        }
        switch (chosen.Id)
        {
            case "sidebar:open": await window.Model.NavigateAsync(request.Pane, path); break;
            case "sidebar:open-in-new-tab": window.Host?.OpenTab(path, window); break;
            case "sidebar:open-in-new-window": window.Host?.Manager.OpenWindow(path, window); break;
            case "sidebar:copy-as-path": await CopyPathsAsync(window, [path]); break;
            default:
                if (request.SidebarActions!.FirstOrDefault(a => "sidebar:" + a.Id == chosen.Id) is { } action) await action.Run();
                break;
        }
    }

    // MARK: copy as path, properties

    public static async Task CopyPathsAsync(WindowContext window, IReadOnlyList<string> paths)
    {
        var text = ContextMenuRules.CopyPathText(paths);
        Of(window).CopiedText = text;
        try
        {
            if (window.Services.Environment is { IsE2E: true } environment)
            {
                // never the developer's clipboard
                File.WriteAllText(Path.Combine(environment.UserData, "clipboard-text.txt"), text);
                return;
            }
            var package = new DataPackage();
            package.SetText(text);
            Clipboard.SetContent(package);
            Clipboard.Flush(); // it stays after the app has closed
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or System.Runtime.InteropServices.COMException)
        {
            await window.TellAsync("The path couldn’t be copied.", "Another program may be using the clipboard.");
        }
    }

    public static async Task PropertiesAsync(WindowContext window, IReadOnlyList<string> paths)
    {
        window.Services.Log.Write($"properties {string.Join(" | ", paths)}");
        var helper = Client(window.Services);
        var reply = await WithinAsync(helper.Send("properties", paths: paths).First, AppPatience);
        if (reply == null) helper.Restart();
        if (reply == null || reply.Error != null)
            await window.TellAsync("The properties couldn’t be shown.", reply?.Error ?? "Windows didn’t answer.");
    }

    // MARK: the test driver

    public static object TestState(WindowContext window)
    {
        var state = Of(window);
        return new
        {
            built = state.Built,
            busy = state.Busy,
            open = state.Open,
            fallbacks = state.Fallbacks,
            helper = client?.ProcessId ?? 0,
            background = state.Current?.Menu.Background,
            sidebar = state.Current?.Menu.Sidebar,
            paths = state.Current?.Menu.Paths,
            shellLoaded = state.Reply?.ShellLoaded,
            items = state.Reply?.Items,
            apps = state.Reply?.Apps,
            chosen = state.Chosen,
            copiedText = state.CopiedText,
        };
    }

    /// <summary>
    /// Stand-ins for the pointer (only the test driver calls them): the menu is built and kept without showing it, and a line is
    /// chosen by id or verb. Windows' lines and other apps never run here, except the lines of the "New" menu.
    /// </summary>
    public static void AddTestCommands(AppRegistry app)
    {
        static string? Text(JsonElement request, string name) =>
            request.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;

        void Add(string id, Func<WindowContext, JsonElement, Task<object?>> run) =>
            app.TestCommands.Add(new TestCommandContribution("contextmenu." + id, 60, run));

        Add("build", async (window, _) =>
        {
            if (Describe(window, window.Model.ActivePane.Id, show: false) is { } request) await ShowAsync(window, request);
            return TestState(window);
        });
        Add("sidebar", async (window, request) =>
        {
            var path = Text(request, "path")!;
            var item = new SidebarItem(path, PathUtil.Name(path)) { Menu = [FavoritesFeature.PinAction(window, path)] };
            await ShowSidebarAsync(window, item, show: false);
            return TestState(window);
        });
        Add("choose", async (window, request) =>
        {
            var state = Of(window);
            if (state.Current is not { } current) throw new InvalidOperationException("no menu was built");
            var verb = Text(request, "verb");
            var choice = new MenuChoice(Text(request, "line"), verb)
            {
                Run = verb != null && ContextMenuRules.MakesNewItem(verb),
            };
            var reply = await WithinAsync(Client(window.Services).Send("choose", choice: choice).First, AppPatience)
                ?? throw new InvalidOperationException("the helper did not answer");
            await RunAsync(window, current, reply);
            return TestState(window);
        });
        Add("close", (window, _) =>
        {
            Client(window.Services).Send("cancel");
            return Task.FromResult<object?>(null);
        });
        Add("fault", (window, request) =>
        {
            Of(window).NextFault = Text(request, "fault");
            return Task.FromResult<object?>(null);
        });
        Add("windows", async (window, _) =>
            (await WithinAsync(Client(window.Services).Send("windows").First, AppPatience))?.Titles ?? []);
        Add("closewindows", async (window, _) =>
        {
            await WithinAsync(Client(window.Services).Send("closewindows").First, AppPatience);
            return null;
        });
    }
}
