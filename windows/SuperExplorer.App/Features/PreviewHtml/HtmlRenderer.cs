using System.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.Web.WebView2.Core;
using SuperExplorer.App.Features.Preview;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.Storage.Streams;

namespace SuperExplorer.App.Features.PreviewHtml;

/// <summary>
/// An HTML page in the pane (w_34): drawn in WebView2 behind the walls of <see cref="HtmlPreview"/>, or its text as Source. Scripts
/// run; the page is still untrusted content. The renderer owns ONE web view for ONE showing: it is made after the selection has
/// rested, ended (its process with it) the moment the selection moves on, and made again — in the mode the user chose — when the
/// file changes on disk. See "HTML and ZIP in the preview pane" in windows\README.md.
/// </summary>
internal sealed class HtmlRenderer : IPreviewRenderer
{
    /// <summary>"Rendered" or "Source": one choice for every page, kept while the app runs.</summary>
    internal static string LastMode = "rendered";

    private readonly WindowContext window;
    private readonly Grid root = new();
    private readonly Grid stage = new();
    private readonly QuietGrid pageHost = new() { HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Stretch };
    private readonly TextBlock message = new();
    private readonly TextBox source = new();
    private readonly TextBlock address = new();
    private readonly SelectorBar switcher = new();
    private FileEntry entry;
    private CancellationTokenSource cancel = new();
    private WebView2? web;
    private CoreWebView2? core;
    private HtmlNavigationGuard guard = new("");
    private HtmlShowingBudget budget = new();
    private readonly List<object> servedLog = [];
    private string mode = LastMode, state = "waiting", sourceState = "idle", sourceText = "", note = "", pageMessage = "";
    private int browserPid;
    private bool disposed;

    public HtmlRenderer(WindowContext window, FileEntry entry)
    {
        this.window = window;
        this.entry = entry;
        All.Add(this);

        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        AutomationProperties.SetAutomationId(root, "preview.html");

        stage.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        stage.PointerWheelChanged += OnWheel;
        AutomationProperties.SetAutomationId(stage, "preview.html.stage");
        AutomationProperties.SetName(stage, "Page");
        AutomationProperties.SetAccessibilityView(stage, AccessibilityView.Content);
        if (window.Services.Environment.IsE2E) pageHost.HideChildren = true;
        root.Children.Add(stage);

        source.IsReadOnly = true;
        source.AcceptsReturn = true;
        source.TextWrapping = TextWrapping.NoWrap;
        source.FontFamily = new FontFamily("Cascadia Mono, Consolas");
        source.FontSize = 12;
        source.Visibility = Visibility.Collapsed;
        source.BorderThickness = new Thickness(0);
        source.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        ScrollViewer.SetHorizontalScrollBarVisibility(source, ScrollBarVisibility.Auto);
        ScrollViewer.SetVerticalScrollBarVisibility(source, ScrollBarVisibility.Auto);
        AutomationProperties.SetAutomationId(source, "preview.html.source");
        AutomationProperties.SetName(source, "Source of " + entry.Name);
        stage.Children.Add(source);

        message.TextWrapping = TextWrapping.Wrap;
        message.TextAlignment = TextAlignment.Center;
        message.HorizontalAlignment = HorizontalAlignment.Center;
        message.VerticalAlignment = VerticalAlignment.Center;
        message.Margin = new Thickness(16);
        message.Opacity = 0.7;
        message.Visibility = Visibility.Collapsed;
        AutomationProperties.SetAutomationId(message, "preview.message");
        stage.Children.Add(message);

        var bar = new StackPanel { Spacing = 4, Margin = new Thickness(0, 6, 0, 0) };
        switcher.Items.Add(new SelectorBarItem { Text = "Rendered", Tag = "rendered" });
        switcher.Items.Add(new SelectorBarItem { Text = "Source", Tag = "source" });
        AutomationProperties.SetAutomationId(switcher, "preview.html.mode");
        AutomationProperties.SetName(switcher, "View");
        foreach (var item in switcher.Items) AutomationProperties.SetAutomationId(item, "preview.html." + (string)item.Tag);
        switcher.SelectedItem = switcher.Items[mode == "source" ? 1 : 0];
        switcher.SelectionChanged += (_, _) => { if (switcher.SelectedItem?.Tag is string chosen) SetMode(chosen); };
        bar.Children.Add(switcher);

        address.Text = entry.Path;
        address.FontSize = 11;
        address.Opacity = 0.7;
        address.TextTrimming = TextTrimming.CharacterEllipsis;
        ToolTipService.SetToolTip(address, entry.Path);
        AutomationProperties.SetAutomationId(address, "preview.html.address");
        bar.Children.Add(address);

        var hint = new TextBlock
        {
            Text = "Scripts run without a network here, and clicks are off. Open in a browser to use the page.",
            FontSize = 11, Opacity = 0.7, TextWrapping = TextWrapping.Wrap,
        };
        AutomationProperties.SetAutomationId(hint, "preview.html.note");
        bar.Children.Add(hint);
        Grid.SetRow(bar, 1);
        root.Children.Add(bar);

        Show();
    }

    internal static readonly List<HtmlRenderer> All = [];

    public FrameworkElement Element => root;

    // MARK: modes

    public string Mode => mode;

    public void SetMode(string chosen)
    {
        if (chosen is not ("rendered" or "source") || chosen == mode || disposed) return;
        mode = LastMode = chosen;
        if (switcher.Items[chosen == "source" ? 1 : 0] != switcher.SelectedItem) switcher.SelectedItem = switcher.Items[chosen == "source" ? 1 : 0];
        Show();
    }

    private void Show()
    {
        cancel.Cancel();
        cancel = new CancellationTokenSource();
        EndWebView();
        message.Visibility = Visibility.Collapsed;
        if (mode == "source")
        {
            source.Visibility = Visibility.Visible;
            state = "source";
            _ = LoadSourceAsync(cancel.Token);
        }
        else
        {
            source.Visibility = Visibility.Collapsed;
            state = "waiting";
            _ = RenderAsync(cancel.Token);
        }
    }

    // MARK: the source

    private async Task LoadSourceAsync(CancellationToken token)
    {
        sourceState = "loading";
        var asked = entry;
        try
        {
            var text = await Task.Run(() => HtmlSourceReader.Read(asked.Path, token), token);
            if (token.IsCancellationRequested || disposed) return;
            if (text == null) { sourceState = "unreadable"; Say("This file can’t be read."); source.Text = ""; return; }
            source.Text = text.Text;
            sourceText = text.Text.Length > 4000 ? text.Text[..4000] : text.Text;
            note = text.Note ?? "";
            sourceState = text.Text.Length == 0 ? "empty" : "ready";
            if (text.Text.Length == 0) Say("This file is empty.");
            else message.Visibility = Visibility.Collapsed;
        }
        catch (OperationCanceledException) { }
    }

    private void Say(string text)
    {
        pageMessage = text;
        message.Text = text;
        message.Visibility = Visibility.Visible;
    }

    // MARK: the page

    private async Task RenderAsync(CancellationToken token)
    {
        try
        {
            // arrowing through a folder of pages makes one web view, not one per page
            await Task.Delay(HtmlPreview.RestMilliseconds, token);
            if (disposed) return;
            if ((entry.Size ?? 0) > HtmlPreview.MaxDocumentBytes)
            {
                state = "tooBig";
                Say("This page is too big to draw here. Its Source still shows.");
                return;
            }
            CoreWebView2Environment environment;
            try { environment = await HtmlWebEnvironment.GetAsync(window); }
            catch (Exception) { state = "unavailable"; Say("This page can’t be previewed here. Open it in a browser instead."); return; }
            if (token.IsCancellationRequested || disposed) return;

            var control = new WebView2
            {
                HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Stretch,
                IsTabStop = false, DefaultBackgroundColor = Microsoft.UI.Colors.White,
            };
            AutomationProperties.SetAutomationId(control, "preview.html.web");
            AutomationProperties.SetName(control, "Page " + entry.Name);
            // the page takes no click, no key and not the keyboard (the guard script and the focus hand-back are the second and third layer)
            if (HtmlWebEnvironment.Up(HtmlWall.Input))
            {
                control.IsHitTestVisible = false;
                control.GotFocus += (_, _) => window.FocusActivePane?.Invoke();
            }
            web = control;
            pageHost.Children.Clear();
            pageHost.Children.Add(control);
            if (!stage.Children.Contains(pageHost)) stage.Children.Insert(0, pageHost);
            HtmlStats.Made();
            state = "starting";
            await control.EnsureCoreWebView2Async(environment);
            if (token.IsCancellationRequested || disposed || web != control) return;
            await ConfigureAsync(control.CoreWebView2, environment, entry, token);
            if (token.IsCancellationRequested || disposed || web != control) return;
            core = control.CoreWebView2;
            try { browserPid = (int)core.BrowserProcessId; } catch (Exception) { }
            core.Navigate(HtmlPreview.DocumentUrl(entry.Path, entry.Modified));
        }
        catch (OperationCanceledException) { }
        catch (Exception error)
        {
            if (token.IsCancellationRequested || disposed) return;
            window.Services.Log.Write($"html preview failed: {error.Message}");
            state = "failed";
            EndWebView();
            Say("This page can’t be previewed here. Open it in a browser instead.");
        }
    }

    private async Task ConfigureAsync(CoreWebView2 web2, CoreWebView2Environment environment, FileEntry page, CancellationToken token)
    {
        var documentUrl = HtmlPreview.DocumentUrl(page.Path, page.Modified);
        guard = new HtmlNavigationGuard(documentUrl);
        budget = new HtmlShowingBudget();
        servedLog.Clear();

        var settings = web2.Settings;
        settings.IsScriptEnabled = true;
        settings.AreDevToolsEnabled = false;
        settings.AreDefaultContextMenusEnabled = false;
        settings.AreDefaultScriptDialogsEnabled = false; // alert / confirm / prompt answer "no" without showing anything
        settings.AreBrowserAcceleratorKeysEnabled = false;
        settings.IsStatusBarEnabled = false;
        settings.IsZoomControlEnabled = false;
        settings.IsPinchZoomEnabled = false;
        settings.IsSwipeNavigationEnabled = false;
        settings.IsGeneralAutofillEnabled = false;
        settings.IsPasswordAutosaveEnabled = false;
        settings.IsBuiltInErrorPageEnabled = false;
        settings.IsWebMessageEnabled = false;   // no script message bridge: window.chrome.webview.postMessage goes nowhere
        settings.AreHostObjectsAllowed = false; // no host objects
        if (HtmlWebEnvironment.Up(HtmlWall.Lockdown)) web2.IsMuted = true;

        web2.NavigationStarting += (_, e) => { if (!guard.Allow(e.Uri, isMainFrame: true)) e.Cancel = true; };
        web2.FrameNavigationStarting += (_, e) => { if (!guard.Allow(e.Uri, isMainFrame: false)) e.Cancel = true; };
        web2.NewWindowRequested += (_, e) => { e.Handled = true; guard.PopupBlocked(); };
        web2.DownloadStarting += (_, e) => { e.Cancel = true; e.Handled = true; };
        web2.PermissionRequested += (_, e) => { e.State = CoreWebView2PermissionState.Deny; e.Handled = true; };
        web2.BasicAuthenticationRequested += (_, e) => { e.Cancel = true; };
        web2.LaunchingExternalUriScheme += (_, e) => { e.Cancel = true; };
        web2.ProcessFailed += (_, e) => { if (!disposed) state = "failed:" + e.ProcessFailedKind; };
        web2.NavigationCompleted += (_, e) => { if (!disposed && web != null && state != "failed") { state = e.IsSuccess ? "ready" : "failed"; } };

        // every request goes through us: the page's own folder is answered from disk, anything else is blocked here
        web2.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All);
        web2.WebResourceRequested += (_, e) => OnRequest(environment, e, page);

        var lockdown = HtmlWebEnvironment.Up(HtmlWall.Lockdown);
        var input = HtmlWebEnvironment.Up(HtmlWall.Input);
        if (lockdown || input) await web2.AddScriptToExecuteOnDocumentCreatedAsync(HtmlPreview.GuardScript(lockdown, input));
        token.ThrowIfCancellationRequested();
    }

    /// <summary>The renderer processes that draw ONLY this page (a process another page shares is not this page's to end).</summary>
    internal Task<int[]> RendererPidsAsync() => HtmlProcesses.RenderersOfAsync(core, HtmlPreview.Origin + HtmlPreview.UrlPath(entry.Path));

    internal async Task<string?> RunScriptAsync(string script) => core == null ? null : await core.ExecuteScriptAsync(script);

    private async void OnRequest(CoreWebView2Environment environment, CoreWebView2WebResourceRequestedEventArgs e, FileEntry page)
    {
        var deferral = e.GetDeferral();
        try
        {
            var url = e.Request.Uri;
            var ours = url.StartsWith(HtmlPreview.Origin + "/", StringComparison.OrdinalIgnoreCase) || string.Equals(url, HtmlPreview.Origin, StringComparison.OrdinalIgnoreCase);
            if (!ours)
            {
                if (HtmlWebEnvironment.Up(HtmlWall.Rules))
                {
                    HtmlStats.RequestBlocked();
                    e.Response = environment.CreateWebResourceResponse(null, 403, "Blocked", "Cache-Control: no-store\r\n");
                    Log(url, 403, "blocked " + e.Request.Method + " " + e.ResourceContext);
                }
                return; // wall down: the request goes on to the network (a test proves the others hold)
            }
            if (disposed) { e.Response = environment.CreateWebResourceResponse(null, 403, "Blocked", ""); return; }
            var found = HtmlResourceResolver.Resolve(page.Path, url, HtmlWebEnvironment.Up(HtmlWall.Folder));
            if (!found.IsOk || found.Path == null)
            {
                HtmlStats.Refused();
                e.Response = environment.CreateWebResourceResponse(null, found.Status, found.Kind.ToString(), Headers("text/plain"));
                Log(url, found.Status, found.Reason);
                return;
            }
            if (found.Kind == HtmlResolutionKind.Resource && !budget.TryTake(found.Length))
            {
                HtmlStats.Refused();
                e.Response = environment.CreateWebResourceResponse(null, 429, "Too many", Headers("text/plain"));
                Log(url, 429, "over the budget of one showing");
                return;
            }
            byte[] bytes;
            try
            {
                bytes = await File.ReadAllBytesAsync(found.Path);
                var limit = found.Kind == HtmlResolutionKind.Document ? HtmlPreview.MaxDocumentBytes : HtmlPreview.MaxResourceBytes;
                if (bytes.LongLength > limit) throw new IOException("grew");
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                HtmlStats.Refused();
                e.Response = environment.CreateWebResourceResponse(null, 404, "Not found", Headers("text/plain"));
                Log(url, 404, "unreadable");
                return;
            }
            var stream = new InMemoryRandomAccessStream();
            await stream.WriteAsync(System.Runtime.InteropServices.WindowsRuntime.WindowsRuntimeBufferExtensions.AsBuffer(bytes));
            stream.Seek(0);
            e.Response = environment.CreateWebResourceResponse(stream, 200, "OK", Headers(found.ContentType ?? "application/octet-stream"));
            HtmlStats.Served();
            Log(url, 200, found.Kind.ToString());
        }
        catch (Exception) { }
        finally { deferral.Complete(); }
    }

    private string Headers(string contentType)
    {
        var b = new StringBuilder();
        b.Append("Content-Type: ").Append(contentType).Append("\r\n");
        if (HtmlWebEnvironment.Up(HtmlWall.Csp)) b.Append("Content-Security-Policy: ").Append(HtmlPreview.ContentSecurityPolicy).Append("\r\n");
        // the page runs in an origin of its own (sandbox), so its own fonts and modules are cross-origin to it
        b.Append("Access-Control-Allow-Origin: *\r\nX-Content-Type-Options: nosniff\r\nCache-Control: no-store\r\n");
        return b.ToString();
    }

    private void Log(string url, int status, string reason)
    {
        lock (servedLog)
            if (servedLog.Count < 100) servedLog.Add(new { path = Uri.TryCreate(url, UriKind.Absolute, out var u) ? u.GetLeftPart(UriPartial.Path) : url, status, reason });
    }

    private void OnWheel(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        // the page is not hit-testable (no clicks), so the wheel is carried to it here
        if (core == null || !HtmlWebEnvironment.Up(HtmlWall.Input)) return;
        var delta = e.GetCurrentPoint(stage).Properties.MouseWheelDelta;
        _ = core.ExecuteScriptAsync($"window.scrollBy(0,{-delta})");
        e.Handled = true;
    }

    // MARK: the end

    private void EndWebView()
    {
        var finished = web;
        var finishedCore = core;
        var prefix = HtmlPreview.Origin + HtmlPreview.UrlPath(entry.Path);
        web = null;
        core = null;
        if (finished == null) return;
        pageHost.Children.Remove(finished);
        HtmlStats.Let();
        HtmlProcesses.End(finished, finishedCore, prefix);
    }

    public bool Update(FileEntry changed)
    {
        entry = changed;
        address.Text = changed.Path;
        Show(); // a new web view, in the mode the user chose
        return true;
    }

    public object? TestState
    {
        get
        {
            string? title = null;
            try { title = core?.DocumentTitle; } catch (Exception) { }
            object[] served;
            lock (servedLog) served = servedLog.ToArray();
            return new
            {
                mode, state, sourceState, title, message = message.Visibility == Visibility.Visible ? pageMessage : null,
                address = address.Text, note, source = sourceText,
                javaScript = core?.Settings.IsScriptEnabled, hostObjects = core?.Settings.AreHostObjectsAllowed, webMessage = core?.Settings.IsWebMessageEnabled,
                devTools = core?.Settings.AreDevToolsEnabled, contextMenus = core?.Settings.AreDefaultContextMenusEnabled, muted = core?.IsMuted,
                allowed = guard.Allowed, blocked = guard.Blocked.Select(b => new { url = b.Url, reason = b.Reason }).ToArray(), popupsBlocked = guard.PopupsBlocked,
                served, budgetFiles = budget.Files, budgetBytes = budget.Bytes,
                browserPid, userDataFolder = HtmlWebEnvironment.UserDataFolder,
                hitTestVisible = web?.IsHitTestVisible, webHasFocus = web?.FocusState.ToString(),
                pageLeft = web != null ? web.ActualWidth : 0, boxWidth = Math.Round(root.ActualWidth, 1), boxHeight = Math.Round(root.ActualHeight, 1),
            };
        }
    }

    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        cancel.Cancel();
        All.Remove(this);
        EndWebView();
    }
}

/// <summary>The text of a page for Source: the first megabyte, at most 20,000 lines, a line cut at 4,000 characters.</summary>
internal static class HtmlSourceReader
{
    public sealed record Result(string Text, string? Note);

    public static Result? Read(string path, CancellationToken token)
    {
        try
        {
            using var stream = new FileStream(PathUtil.ForApi(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var limit = 1_000_000;
            var buffer = new byte[(int)Math.Min(stream.Length, limit)];
            var read = 0;
            while (read < buffer.Length)
            {
                token.ThrowIfCancellationRequested();
                var n = stream.Read(buffer, read, buffer.Length - read);
                if (n == 0) break;
                read += n;
            }
            var cutBytes = stream.Length > limit;
            var text = Decode(buffer.AsSpan(0, read));
            if (cutBytes && text.LastIndexOf('\n') is > 0 and var last) text = text[..last];
            var lines = text.Split('\n');
            string? note = cutBytes ? "Showing the first 1 MB" : null;
            if (lines.Length > 20_000) { lines = lines[..20_000]; note = "Showing the first 20,000 lines"; }
            var cutLine = false;
            for (var i = 0; i < lines.Length; i++)
                if (lines[i].Length > 4000) { lines[i] = lines[i][..4000] + "…"; cutLine = true; }
            _ = cutLine;
            return new Result(string.Join('\n', lines).TrimEnd('\r', '\n').Replace("\r\n", "\n").Replace('\r', '\n').Replace("\n", "\r"), note);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    private static string Decode(ReadOnlySpan<byte> bytes)
    {
        if (bytes.Length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) return Encoding.UTF8.GetString(bytes[3..]);
        if (bytes.Length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) return Encoding.Unicode.GetString(bytes[2..]);
        if (bytes.Length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) return Encoding.BigEndianUnicode.GetString(bytes[2..]);
        try { return new UTF8Encoding(false, true).GetString(bytes); }
        catch (DecoderFallbackException) { return Encoding.Latin1.GetString(bytes); }
    }
}

/// <summary>
/// The grid that holds the web view. Under e2e it shows no children to UI Automation: the managed client of the tests fails
/// (IndexOutOfRange) on a Chromium tree that changes while it is walked. The page's title and text are read through the state.
/// </summary>
internal sealed partial class QuietGrid : Grid
{
    public bool HideChildren { get; set; }
    protected override AutomationPeer OnCreateAutomationPeer() => new QuietPeer(this);

    private sealed class QuietPeer(QuietGrid owner) : FrameworkElementAutomationPeer(owner)
    {
        protected override IList<AutomationPeer> GetChildrenCore() => owner.HideChildren ? [] : base.GetChildrenCore();
    }
}
