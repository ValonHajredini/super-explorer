using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;
using SuperExplorer.App.Chrome;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.DragDrop;
using SuperExplorer.App.Features.PreviewHtml;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.ApplicationModel.DataTransfer;

namespace SuperExplorer.App.Features.Terminal;

/// <summary>
/// A terminal pane: xterm.js in a WebView2 that loads only the app's own page. The page draws and reports; the shell, the
/// clipboard and the app's keys are handled here.
/// </summary>
internal sealed class TerminalView : IPaneView
{
    private const string Origin = "https://se-terminal.invalid";
    private static readonly List<TerminalView> Live = [];

    private readonly PaneContext context;
    private readonly Grid root = new();
    private readonly QuietGrid host = new();
    private readonly TextBlock message = new();
    private readonly TerminalSession session;
    private WebView2? web;
    private CoreWebView2? core;
    private bool creating, closed, wantsFocus;

    public bool IsReady { get; private set; }
    public WindowContext Window => context.Window;
    public FrameworkElement Element => root;

    public TerminalView(PaneContext context)
    {
        this.context = context;
        var service = TerminalService.For(context.Window.Services);
        session = service.For(context.PaneId, context.Pane.Path);
        session.Attach(this);
        Live.Add(this);

        AutomationProperties.SetAutomationId(host, "terminal");
        if (context.Window.Services.Environment.IsE2E) host.HideChildren = true;
        root.Children.Add(host);
        message.TextWrapping = TextWrapping.Wrap;
        message.Margin = new Thickness(16);
        message.Visibility = Visibility.Collapsed;
        AutomationProperties.SetAutomationId(message, "terminal.message");
        root.Children.Add(message);
        root.ActualThemeChanged += (_, _) => Theme();
        root.Loaded += (_, _) => _ = CreateAsync();

        // files dragged from the app (and from Explorer) type their quoted paths
        root.AllowDrop = true;
        root.Background = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Transparent);
        root.AddHandler(UIElement.DragOverEvent, new DragEventHandler(OnDragOver), handledEventsToo: true);
        root.AddHandler(UIElement.DropEvent, new DragEventHandler(OnDrop), handledEventsToo: true);
    }

    private async Task CreateAsync()
    {
        if (creating || closed) return;
        creating = true;
        try
        {
            var environment = await TerminalWeb.GetAsync(context.Window.Services.Environment);
            if (closed) return;
            var control = new WebView2 { Tag = KeyRouter.RawKeys };
            AutomationProperties.SetAutomationId(control, "terminal.web");
            AutomationProperties.SetName(control, "Terminal");
            web = control;
            host.Children.Add(control);
            await control.EnsureCoreWebView2Async(environment);
            if (closed || web != control) return;
            core = control.CoreWebView2;
            var settings = core.Settings;
            settings.AreDevToolsEnabled = false;
            settings.AreDefaultContextMenusEnabled = false;
            settings.AreDefaultScriptDialogsEnabled = false;
            settings.AreBrowserAcceleratorKeysEnabled = false;
            settings.IsStatusBarEnabled = false;
            settings.IsZoomControlEnabled = false;
            settings.IsPinchZoomEnabled = false;
            settings.IsSwipeNavigationEnabled = false;
            settings.IsGeneralAutofillEnabled = false;
            settings.IsPasswordAutosaveEnabled = false;
            settings.AreHostObjectsAllowed = false;
            settings.IsWebMessageEnabled = true;
            core.SetVirtualHostNameToFolderMapping("se-terminal.invalid", Path.Combine(AppContext.BaseDirectory, "Assets", "terminal"),
                CoreWebView2HostResourceAccessKind.DenyCors);
            // the page is the app's own and goes nowhere else; nothing it asks for (the clipboard among it) is granted
            core.NavigationStarting += (_, e) => { if (!e.Uri.StartsWith(Origin + "/", StringComparison.OrdinalIgnoreCase)) e.Cancel = true; };
            core.NewWindowRequested += (_, e) => e.Handled = true;
            core.DownloadStarting += (_, e) => { e.Cancel = true; e.Handled = true; };
            core.PermissionRequested += (_, e) => { e.State = CoreWebView2PermissionState.Deny; e.Handled = true; };
            core.LaunchingExternalUriScheme += (_, e) => e.Cancel = true;
            core.ProcessFailed += (_, e) => { if (!closed) Say("The terminal stopped drawing. Close the pane and open it again."); };
            core.WebMessageReceived += OnMessage;
            core.Navigate(Origin + "/index.html");
        }
        catch (Exception error)
        {
            context.Window.Services.Log.Write($"terminal view: {error.Message}");
            Say("The terminal can’t be shown here: the WebView2 runtime did not start.");
        }
    }

    private void Say(string text)
    {
        message.Text = text;
        message.Visibility = Visibility.Visible;
    }

    private void Post(object value)
    {
        if (closed || core == null) return;
        try { core.PostWebMessageAsJson(JsonSerializer.Serialize(value)); }
        catch (Exception e) when (e is System.Runtime.InteropServices.COMException or InvalidOperationException) { }
    }

    public void Write(byte[] data) => Post(new { type = "output", data = Convert.ToBase64String(data), bytes = data.Length });
    public void Replay(byte[] data) => Post(new { type = "replay", data = Convert.ToBase64String(data) });

    private void Theme()
    {
        var dark = root.ActualTheme == ElementTheme.Dark;
        Post(new { type = "theme", theme = TerminalColors.For(dark) });
        if (web != null) web.DefaultBackgroundColor = dark ? Windows.UI.Color.FromArgb(255, 0x1F, 0x1F, 0x1F) : Microsoft.UI.Colors.White;
    }

    public void FocusContent()
    {
        if (!IsReady || web == null)
        {
            wantsFocus = true;
            return;
        }
        web.Focus(FocusState.Programmatic);
        Post(new { type = "focus" });
    }

    private void OnMessage(CoreWebView2 sender, CoreWebView2WebMessageReceivedEventArgs e)
    {
        if (closed || !e.Source.StartsWith(Origin + "/", StringComparison.OrdinalIgnoreCase)) return;
        using var document = JsonDocument.Parse(e.WebMessageAsJson);
        var m = document.RootElement;
        string Text(string name) => m.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString()! : "";
        int Number(string name) => m.TryGetProperty(name, out var v) && v.TryGetInt32(out var n) ? n : 0;
        switch (Text("type"))
        {
            case "ready":
                IsReady = true;
                Post(new { type = "init", appChords = TerminalRules.AppChords, reportScreen = context.Window.Services.Environment.IsE2E });
                Theme();
                session.Ready(Number("columns"), Number("rows"));
                if (wantsFocus && context.Window.Model.ActiveTab.ActivePaneId == context.PaneId) FocusContent();
                wantsFocus = false;
                break;
            case "data": session.Input(Text("data")); break;
            case "command": session.Command = Text("text"); break;
            case "resize": session.Resize(Number("columns"), Number("rows")); break;
            case "ack": session.Acknowledge(Number("bytes")); break;
            case "mark": session.Mark(Text("payload")); break;
            case "screen": session.Screen = Text("text"); break;
            case "selection": session.Selection = Text("text"); break;
            case "copy":
                Copy();
                if (m.TryGetProperty("clear", out _)) Post(new { type = "clearSelection" });
                break;
            case "paste": _ = PasteAsync(); break;
            case "clear": Clear(); break;
            case "key": RunKey(Text("chord")); break;
            case "drop":
                var paths = e.AdditionalObjects.OfType<CoreWebView2File>().Select(f => f.Path).ToList();
                TypePaths(paths);
                break;
        }
    }

    /// <summary>A chord that is the app's, pressed in the terminal: the command it names runs.</summary>
    private void RunKey(string chord)
    {
        if (!TerminalRules.AppChords.Contains(chord) || KeyChord.Parse(chord) is not { } parsed || context.Window.ModalOpen) return;
        var command = context.Window.CommandContext(context.PaneId);
        var found = context.Window.Registry.Commands.Items.FirstOrDefault(c => c.Keys == parsed && c.IsEnabled(command));
        if (found != null) _ = found.Run(command);
    }

    // MARK: copy, paste, select all, clear

    public void Copy()
    {
        if (session.Selection.Length > 0) TerminalClipboard.Write(context.Window.Services, session.Selection);
    }

    public async Task PasteAsync()
    {
        var (files, text) = await TerminalClipboard.ReadAsync(context.Window.Services);
        if (files.Count > 0) TypePaths(files);
        else if (text.Length > 0) Post(new { type = "paste", text = TerminalText.PasteText(text) });
    }

    public void SelectAll() => Post(new { type = "selectAll" });
    public void Clear()
    {
        Post(new { type = "clear" });
        session.Cleared();
    }

    /// <summary>Files dropped or pasted: their quoted paths, and never Enter.</summary>
    public void TypePaths(IReadOnlyList<string> paths)
    {
        var text = TerminalText.Paths(session.Kind, paths);
        if (text.Length == 0) return;
        Post(new { type = "paste", text });
        context.Window.Model.ActivatePane(context.PaneId);
        FocusContent();
    }

    private void OnDragOver(object sender, DragEventArgs args)
    {
        if (!DropTargets.CarriesFiles(args.DataView)) return;
        args.Handled = true;
        args.AcceptedOperation = args.AllowedOperations.HasFlag(DataPackageOperation.Copy) ? DataPackageOperation.Copy
            : args.AllowedOperations.HasFlag(DataPackageOperation.Link) ? DataPackageOperation.Link : DataPackageOperation.None;
        args.DragUIOverride.Caption = "Type the path";
    }

    private async void OnDrop(object sender, DragEventArgs args)
    {
        if (!DropTargets.CarriesFiles(args.DataView)) return;
        args.Handled = true;
        var deferral = args.GetDeferral();
        IReadOnlyList<string> paths;
        try
        {
            // the source is told "copy": nothing it dragged is ever moved
            args.AcceptedOperation = DataPackageOperation.Copy;
            paths = await FileDrag.ReadAsync(args.DataView);
        }
        finally { deferral.Complete(); }
        DropService.For(context.Window).DragEnded();
        TypePaths(paths);
    }

    public void Close()
    {
        if (closed) return;
        closed = true;
        IsReady = false;
        Live.Remove(this);
        if (web != null)
        {
            host.Children.Remove(web);
            web.Close();
        }
        web = null;
        core = null;
    }
}

/// <summary>The terminal's colours, light and dark (the Mac's 16 ANSI colours).</summary>
internal static class TerminalColors
{
    private static readonly string[] Names =
    [
        "black", "red", "green", "yellow", "blue", "magenta", "cyan", "white",
        "brightBlack", "brightRed", "brightGreen", "brightYellow", "brightBlue", "brightMagenta", "brightCyan", "brightWhite",
    ];
    private static readonly string[] Light =
    [
        "1D1D1F", "C4262B", "1C7A45", "8A6200", "0A64D8", "9A3BB3", "0A7A8A", "8E8E93",
        "6E6E73", "E5484D", "2E9E6A", "B07D00", "2F6FDB", "B04FD0", "1A98AA", "AEAEB2",
    ];
    private static readonly string[] Dark =
    [
        "48484A", "FF6A61", "32D74B", "FFD60A", "5EADFF", "DA8FFF", "64D2FF", "D1D1D6",
        "8E8E93", "FF8A80", "66E07F", "FFE26A", "8CC4FF", "E8B0FF", "94E1FF", "FFFFFF",
    ];

    public static Dictionary<string, string> For(bool dark)
    {
        var colors = new Dictionary<string, string>
        {
            ["background"] = dark ? "#1F1F1F" : "#FFFFFF",
            ["foreground"] = dark ? "#E4E4E4" : "#1B1B1B",
            ["cursor"] = dark ? "#E4E4E4" : "#1B1B1B",
            ["selectionBackground"] = dark ? "#264F78" : "#ADD6FF",
        };
        for (var i = 0; i < Names.Length; i++) colors[Names[i]] = "#" + (dark ? Dark : Light)[i];
        return colors;
    }
}
