using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Preview;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.TextPreview;

/// <summary>
/// Text, code and Markdown in the preview pane (w_32): coloured and numbered lines for 28 languages, Markdown rendered or as
/// source, a size-bounded read (1 MB, 20,000 lines, 4,000 characters a line) that says which bound applied, a sentence for a file
/// that is binary, empty or unreadable, and Find in the shown text. Nothing in a file is ever run, loaded or followed on its own.
/// </summary>
public sealed class PreviewTextFeature : Feature
{
    private const string TestDelayVariable = "SE_PREVIEW_DELAY_MS";
    private static int copies;
    private static string? lastCopy;

    private static TextRenderer? Active(Model.WindowContext window) =>
        PreviewPane.For(window) is { IsShown: true, Renderer: TextRenderer text } ? text : null;

    public override void Register(AppRegistry app)
    {
        app.PreviewRenderers.Add(new PreviewRendererContribution("preview.text", 30,
            entry => TextKinds.ScoreOf(entry.Name, entry.Extension, entry.IsDirectory || entry.IsLink),
            context => new TextRenderer(context.Window, context.Entry)));

        app.PreviewInfoRows.Add(new PreviewInfoRowContribution("preview.row.lines", 25, "Lines", 0,
            entry => TextKinds.ScoreOf(entry.Name, entry.Extension, entry.IsDirectory || entry.IsLink) > 0 && TextLoading.LinesLabel(entry) is { } lines
                ? new PreviewRowValue.Text(lines) : null));
        app.PreviewInfoRows.Add(new PreviewInfoRowContribution("preview.row.encoding", 26, "Encoding", 0,
            entry => TextKinds.ScoreOf(entry.Name, entry.Extension, entry.IsDirectory || entry.IsLink) > 0 && TextLoading.EncodingLabel(entry) is { } encoding
                ? new PreviewRowValue.Text(encoding) : null));

        app.PreviewActions.Add(new PreviewActionContribution("preview.text.copy", 45, PreviewActionPlacement.More, "Copy text",
            context =>
            {
                if (Active(context.Window)?.WholeText is not { } text) return Task.CompletedTask;
                copies++;
                lastCopy = text.Length <= 200 ? text : text[..200];
                // a test never touches the real clipboard
                if (context.Window.Services.Environment.IsE2E) return Task.CompletedTask;
                var package = new Windows.ApplicationModel.DataTransfer.DataPackage();
                package.SetText(text);
                Windows.ApplicationModel.DataTransfer.Clipboard.SetContent(package);
                return Task.CompletedTask;
            })
        { When = context => Active(context.Window)?.WholeText != null });

        app.Commands.Add(new Command("preview.text.toggle-markdown", 106, "Markdown source", context =>
        {
            Active(context.Window)?.ToggleMarkdown();
            return Task.CompletedTask;
        })
        {
            Menu = new MenuPlacement("View", 9),
            When = context => Active(context.Window) is { IsMarkdown: true },
            MenuTitle = context => Active(context.Window) is { IsMarkdown: true, ShowsSource: true } ? "Show rendered Markdown" : "Show Markdown source",
        });

        app.Commands.Add(new Command("preview.text.find", 107, "Find in preview", context =>
        {
            Active(context.Window)?.OpenFind();
            return Task.CompletedTask;
        })
        {
            Menu = new MenuPlacement("Edit", 7),
            When = context => Active(context.Window) is { WholeText: not null },
        });

        app.Overlays.Add(new OverlayContribution("preview-text.test-delay", 47, window =>
        {
            // only a test makes reading slower, to see requests pile up and be cancelled
            if (window.Services.Environment.IsE2E && int.TryParse(Environment.GetEnvironmentVariable(TestDelayVariable), out var delay))
                TextLoading.SetTestDelay(delay);
            return null;
        }));
        app.TestStates.Add(new TestStateContribution("preview-text", 63, _ => new { loader = TextLoading.Stats, copies, lastCopy }));

        // a test cannot press the link question's buttons through the dialog of another thread: it answers by this
        app.TestCommands.Add(new TestCommandContribution("preview.text.click-link", 90, (window, _) =>
            Task.FromResult<object?>(new { asked = Active(window)?.ClickFirstLink() ?? false })));
        app.TestCommands.Add(new TestCommandContribution("preview.text.e2e-find", 92, (window, request) =>
        {
            Active(window)?.E2EFind(request.TryGetProperty("query", out var q) ? q.GetString() : null, request.TryGetProperty("step", out var st) ? st.GetInt32() : 0);
            return Task.FromResult<object?>("done");
        }));
        app.TestCommands.Add(new TestCommandContribution("preview.text.answer-link", 91, (window, request) =>
            Task.FromResult<object?>(new { answered = Active(window)?.AnswerLink(request.GetProperty("answer").GetString() ?? "cancel") ?? false })));
    }
}
