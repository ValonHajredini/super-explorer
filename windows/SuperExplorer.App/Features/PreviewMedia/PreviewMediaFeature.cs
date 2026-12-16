using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Preview;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.PreviewMedia;

/// <summary>
/// Video and audio in the preview pane (w_36, the Mac's P6): a poster frame and the player's own controls for a video, a card with
/// the cover art and the tags for a sound; nothing autoplays. Windows' media player (<c>MediaPlayerElement</c>) plays; a short probe off
/// the UI thread supplies the facts for the rows (Duration, Dimensions, Frame rate, Codecs). See "Video and audio in the preview pane
/// (w_36)" in windows\README.md.
/// </summary>
public sealed class PreviewMediaFeature : Feature
{
    private const string TestDelayVariable = "SE_PREVIEW_DELAY_MS";

    public override void Register(AppRegistry app)
    {
        // 18: below images and pages (20), above text
        app.PreviewRenderers.Add(new PreviewRendererContribution("preview.media", 18,
            entry => !entry.IsDirectory && !entry.IsLink && entry.Size != 0 && PreviewMediaKinds.Kind(entry.Extension, entry.Size) != null ? 18 : 0,
            context => new MediaRenderer(context.Window, context.Entry)));

        app.PreviewInfoRows.Add(Row("preview.row.duration", 22, "Duration", f => f.Duration is { } d ? PreviewMediaFormat.Duration(d) : null));
        app.PreviewInfoRows.Add(Row("preview.row.media-dimensions", 24, "Dimensions", f => f is { Width: { } w, Height: { } h } ? PreviewMediaFormat.Dimensions(w, h) : null));
        app.PreviewInfoRows.Add(Row("preview.row.frame-rate", 26, "Frame rate", f => f.FrameRate is { } r ? PreviewMediaFormat.FrameRate(r) : null));
        app.PreviewInfoRows.Add(Row("preview.row.codecs", 28, "Codecs", f => PreviewMediaFormat.Codecs(f.Codecs)));

        app.Commands.Add(new Command("preview.media.play-pause", 120, "Play", context =>
        {
            Renderer(context)?.TogglePlay();
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse("ctrl+alt+enter"),
            Menu = new MenuPlacement("View", 14),
            MenuTitle = context => Renderer(context) is { IsPlaying: true } ? "Pause" : "Play",
            When = context => Renderer(context) is { CanPlay: true },
        });

        app.Overlays.Add(new OverlayContribution("preview-media.test-delay", 48, window =>
        {
            // only a test makes probing slower, to see requests pile up and be cancelled
            if (window.Services.Environment.IsE2E && int.TryParse(Environment.GetEnvironmentVariable(TestDelayVariable), out var delay))
                MediaLoading.SetTestDelay(delay);
            return null;
        }));

        // a window cannot be minimised by a test's mouse: the same call the minimise button makes
        app.TestCommands.Add(new TestCommandContribution("preview-media.e2e-minimize", 65, (window, request) =>
        {
            if (window.Host is { } host) (host.AppWindow.Presenter as Microsoft.UI.Windowing.OverlappedPresenter)?.Minimize();
            return Task.FromResult<object?>(new { ok = window.Host != null });
        }));
        app.TestCommands.Add(new TestCommandContribution("preview-media.e2e-restore", 66, (window, request) =>
        {
            if (window.Host is { } host) host.Restore();
            return Task.FromResult<object?>(new { ok = window.Host != null });
        }));
        app.TestStates.Add(new TestStateContribution("preview-media", 65, _ => new
        {
            playing = MediaPlayback.PlayingCount, live = MediaLoading.Live, probe = MediaLoading.Stats,
        }));
    }

    private static PreviewInfoRowContribution Row(string id, int order, string label, Func<MediaFacts, string?> text) =>
        new(id, order, label, 0, entry =>
            PreviewMediaKinds.Kind(entry.Extension, entry.Size) != null && MediaLoading.FactsOf(entry) is { Outcome: MediaOutcome.Playable } facts && text(facts) is { } value
                ? new PreviewRowValue.Text(value)
                : null);

    private static MediaRenderer? Renderer(CommandContext context) =>
        PreviewPane.For(context.Window) is { IsShown: true, Renderer: MediaRenderer renderer } ? renderer : null;
}
