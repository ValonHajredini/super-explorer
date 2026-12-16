using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Preview;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.PreviewPdf;

/// <summary>
/// PDFs in the preview pane (w_33, the Mac's P3). Windows.Data.Pdf draws the pages; this app's reader (Core, <c>Preview/Pdf</c>) supplies
/// the links and the text for Find. The renderer, its commands (Find in PDF, next / previous page) and the "Pages" row of the card. See
/// "PDFs in the preview pane (w_33)" in windows\README.md for why this and not the Edge web view.
/// </summary>
public sealed class PreviewPdfFeature : Feature
{
    private const string TestDelayVariable = "SE_PREVIEW_DELAY_MS";

    public override void Register(AppRegistry app)
    {
        app.PreviewRenderers.Add(new PreviewRendererContribution("preview.pdf", 20,
            entry => !entry.IsDirectory && !entry.IsLink && entry.Size != 0 && PdfPreview.IsPdf(entry.Extension) ? 20 : 0,
            context => new PdfRenderer(context.Window, context.Entry)));

        app.PreviewInfoRows.Add(new PreviewInfoRowContribution("preview.row.pages", 16, "Pages", 0,
            entry => PdfPreview.IsPdf(entry.Extension) && PdfLoading.Pages(entry) is { } pages ? new PreviewRowValue.Text(pages.ToString("N0")) : null));

        app.Commands.Add(new Command("preview.pdf.find", 110, "Find in PDF", context =>
        {
            Renderer(context)?.ShowFind();
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse("ctrl+alt+f"),
            KeysWorkInText = true,
            Menu = new MenuPlacement("Edit", 9),
            When = context => Renderer(context) is { IsLoaded: true },
        });
        app.Commands.Add(new Command("preview.pdf.find-next", 111, "Find next in PDF", context =>
        {
            Renderer(context)?.FindNext();
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse("f3"),
            KeysWorkInText = true,
            Menu = new MenuPlacement("Edit", 9),
            When = context => Renderer(context) is { HasMatches: true },
        });
        app.Commands.Add(new Command("preview.pdf.find-previous", 112, "Find previous in PDF", context =>
        {
            Renderer(context)?.FindPrevious();
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse("shift+f3"),
            KeysWorkInText = true,
            Menu = new MenuPlacement("Edit", 9),
            When = context => Renderer(context) is { HasMatches: true },
        });
        app.Commands.Add(new Command("preview.pdf.next-page", 113, "Next PDF page", context =>
        {
            Renderer(context)?.NextPage();
            return Task.CompletedTask;
        })
        {
            Menu = new MenuPlacement("View", 13),
            When = context => Renderer(context) is { CanGoNext: true },
        });
        app.Commands.Add(new Command("preview.pdf.previous-page", 114, "Previous PDF page", context =>
        {
            Renderer(context)?.PreviousPage();
            return Task.CompletedTask;
        })
        {
            Menu = new MenuPlacement("View", 13),
            When = context => Renderer(context) is { CanGoPrevious: true },
        });

        app.Overlays.Add(new OverlayContribution("preview-pdf.test-delay", 47, window =>
        {
            // only a test makes opening and drawing slower, to see requests pile up and be cancelled
            if (window.Services.Environment.IsE2E && int.TryParse(Environment.GetEnvironmentVariable(TestDelayVariable), out var delay))
                PdfLoading.SetTestDelay(delay);
            return null;
        }));
        // a test jumps to a page of a long document without scrolling for it
        app.TestCommands.Add(new TestCommandContribution("preview.pdf.e2e-goto", 64, (window, request) =>
        {
            var page = request.GetProperty("page").GetInt32();
            if (PreviewPane.For(window) is { Renderer: PdfRenderer renderer }) renderer.GoToPage(page);
            return Task.FromResult<object?>(new { ok = true });
        }));
        app.TestStates.Add(new TestStateContribution("preview-pdf", 63, _ => PdfLoading.Stats));
    }

    private static PdfRenderer? Renderer(CommandContext context) =>
        PreviewPane.For(context.Window) is { IsShown: true, Renderer: PdfRenderer renderer } ? renderer : null;
}
