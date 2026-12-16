using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Preview;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.PreviewSheet;

/// <summary>
/// CSV, TSV, XLSX and ODS in the preview pane (w_35, the Mac's P5): a read-only grid with column letters, row numbers, sheet tabs,
/// a bold header row and right-aligned numbers; a formula cell shows the value the file cached (Values / Formulas switch); limits
/// say "Showing the first N rows". The readers are Core's — no Office, no library; hostile files get a sentence.
/// </summary>
public sealed class PreviewSheetFeature : Feature
{
    private const string TestDelayVariable = "SE_SHEET_DELAY_MS";

    private static SheetRenderer? Active(Model.WindowContext window) =>
        PreviewPane.For(window) is { IsShown: true, Renderer: SheetRenderer sheet } ? sheet : null;

    public override void Register(AppRegistry app)
    {
        app.PreviewRenderers.Add(new PreviewRendererContribution("preview.sheet", 24,
            entry => !entry.IsDirectory && !entry.IsLink && SheetFormats.ForExtension(entry.Extension) != null ? 25 : 0,
            context => new SheetRenderer(context.Window, context.Entry)));

        app.PreviewInfoRows.Add(new PreviewInfoRowContribution("preview.row.sheets", 27, "Sheets", 0,
            entry => SheetLoading.SheetsLabel(entry) is { } sheets ? new PreviewRowValue.Text(sheets) : null));
        app.PreviewInfoRows.Add(new PreviewInfoRowContribution("preview.row.delimiter", 28, "Delimiter", 0,
            entry => SheetLoading.DelimiterLabel(entry) is { } delimiter ? new PreviewRowValue.Text(delimiter) : null));
        app.PreviewInfoRows.Add(new PreviewInfoRowContribution("preview.row.sheet-encoding", 29, "Encoding", 0,
            entry => SheetLoading.EncodingLabel(entry) is { } encoding ? new PreviewRowValue.Text(encoding) : null));

        app.Overlays.Add(new OverlayContribution("preview-sheet.test-delay", 48, window =>
        {
            // only a test makes opening slower, to see requests pile up and be cancelled
            if (window.Services.Environment.IsE2E && int.TryParse(Environment.GetEnvironmentVariable(TestDelayVariable), out var delay))
                SheetLoading.SetTestDelay(delay);
            return null;
        }));
        // a tab or the switch can be pressed with the mouse; these commands do the same without the window in front
        app.TestCommands.Add(new TestCommandContribution("preview.sheet.e2e-tab", 93, (window, request) =>
        {
            Active(window)?.SelectSheet(request.GetProperty("index").GetInt32());
            return Task.FromResult<object?>("done");
        }));
        app.TestCommands.Add(new TestCommandContribution("preview.sheet.e2e-mode", 94, (window, request) =>
        {
            Active(window)?.SelectMode(request.GetProperty("formulas").GetBoolean());
            return Task.FromResult<object?>("done");
        }));
        app.TestStates.Add(new TestStateContribution("preview-sheet", 65, _ => SheetLoading.Stats));
    }
}
