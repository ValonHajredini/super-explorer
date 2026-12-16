using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Preview;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.PreviewHtml;

/// <summary>
/// HTML in the preview pane (w_34, the Mac's P4): a page is drawn in WebView2 behind eight walls (see <see cref="HtmlPreview"/> and
/// "HTML and ZIP in the preview pane" in windows\README.md), with a Rendered / Source switch. Scripts run; the page is untrusted.
/// </summary>
public sealed class PreviewHtmlFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        // 20, like the image renderer: a page is a document nobody wants as text first
        app.PreviewRenderers.Add(new PreviewRendererContribution("preview.html", 20,
            entry => !entry.IsDirectory && !entry.IsLink && HtmlPreview.IsPage(entry.Extension) ? 20 : 0,
            context => new HtmlRenderer(context.Window, context.Entry)));

        static bool Showing(CommandContext c) => PreviewPane.For(c.Window) is { IsShown: true, Renderer: HtmlRenderer };
        app.Commands.Add(new Command("preview.html.rendered", 110, "Show the page rendered", c =>
        {
            if (PreviewPane.For(c.Window)?.Renderer is HtmlRenderer html) html.SetMode("rendered");
            return Task.CompletedTask;
        })
        { When = Showing, Checked = c => PreviewPane.For(c.Window)?.Renderer is HtmlRenderer { Mode: "rendered" } });
        app.Commands.Add(new Command("preview.html.source", 111, "Show the page’s source", c =>
        {
            if (PreviewPane.For(c.Window)?.Renderer is HtmlRenderer html) html.SetMode("source");
            return Task.CompletedTask;
        })
        { When = Showing, Checked = c => PreviewPane.For(c.Window)?.Renderer is HtmlRenderer { Mode: "source" } });

        app.TestStates.Add(new TestStateContribution("preview-html", 63, _ => new { stats = HtmlStats.State, processes = HtmlProcesses.State }));
        app.TestCommands.Add(new TestCommandContribution("preview-html.e2e-renderers", 63, async (window, _) =>
        {
            var renderer = PreviewPane.For(window)?.Renderer as HtmlRenderer;
            return new { pids = renderer == null ? [] : await renderer.RendererPidsAsync() };
        }));
        app.TestCommands.Add(new TestCommandContribution("preview-html.e2e-script", 64, async (window, request) =>
        {
            // runs a script in the page the way the app would (a test reads what the page found out); never a way for the page to reach us
            var renderer = PreviewPane.For(window)?.Renderer as HtmlRenderer;
            return new { result = renderer == null ? null : await renderer.RunScriptAsync(request.GetProperty("script").GetString() ?? "") };
        }));
    }
}
