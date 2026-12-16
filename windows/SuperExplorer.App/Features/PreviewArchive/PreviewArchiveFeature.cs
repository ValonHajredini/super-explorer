using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Preview;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.PreviewArchive;

/// <summary>
/// A ZIP in the preview pane (w_34, the Mac's P4): its contents as a tree with sizes, read from the central directory only, with
/// Extract here / Extract to… (w_30's commands). Which files are archives is w_30's <see cref="ZipNames"/>.
/// </summary>
public sealed class PreviewArchiveFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        app.PreviewRenderers.Add(new PreviewRendererContribution("preview.archive", 25, // 20, like images and pages
            entry => !entry.IsDirectory && !entry.IsLink && entry.Size != 0 && ZipNames.IsArchive(entry.Name) ? 20 : 0,
            context => new ZipRenderer(context.Window, context.Entry)));
        app.TestStates.Add(new TestStateContribution("preview-archive", 64, _ => ZipLoading.Stats));
    }
}
