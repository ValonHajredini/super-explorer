using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Preview;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.PreviewImage;

/// <summary>
/// Pictures in the preview pane (w_31): decoded with the Windows Imaging Component at the size they are drawn at, fitted, zoomed,
/// turned. A renderer contribution like every later one (text, PDF, HTML…): it scores the entry from its extension alone and loads
/// off the UI thread.
/// </summary>
public sealed class PreviewImageFeature : Feature
{
    private const string TestDelayVariable = "SE_PREVIEW_DELAY_MS";

    public override void Register(AppRegistry app)
    {
        app.PreviewRenderers.Add(new PreviewRendererContribution("preview.image", 10,
            entry => !entry.IsDirectory && !entry.IsLink && entry.Size != 0 && PreviewKinds.IsImage(entry.Extension) ? 20 : 0,
            context => new ImageRenderer(context.Window, context.Entry)));

        app.PreviewInfoRows.Add(new PreviewInfoRowContribution("preview.row.dimensions", 15, "Dimensions", 0,
            entry => ImageDecoding.Dimensions(entry) is { } size ? new PreviewRowValue.Text(ImageZoom.Dimensions(size.Width, size.Height)) : null));

        app.Overlays.Add(new OverlayContribution("preview-image.test-delay", 46, window =>
        {
            // only a test makes decoding slower, to see requests pile up and be cancelled
            if (window.Services.Environment.IsE2E && int.TryParse(Environment.GetEnvironmentVariable(TestDelayVariable), out var delay))
                ImageDecoding.SetTestDelay(delay);
            return null;
        }));
        app.TestStates.Add(new TestStateContribution("preview-image", 62, _ => ImageDecoding.Stats));
    }
}
