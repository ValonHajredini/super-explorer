import AppKit
import SuperExplorerCore

/// Spreadsheets in the preview pane: CSV / TSV, .xlsx and .ods as a read-only grid with sheet tabs and the formulas' cached values
/// (Hap's E4.4). The old binary .xls is recognised and says "Preview not available for this format." — reading it needs a library.
/// Score 25: above the image renderer (20) and the text renderer, which never claims CSV / TSV, below nothing that is more specific.
final class PreviewSheetFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.previewRenderers.add(
            PreviewRendererContribution(
                id: "preview.sheet", order: 25,
                match: { entry in
                    !entry.isDirectoryOnDisk && SheetFormat.format(forExtension: entry.ext) != nil ? 25 : 0
                },
                make: { entry in SheetPreviewViewController(entry: entry) }))

        // information the file gave once it was read: how many sheets, a CSV's delimiter and encoding
        app.previewInfoRows.add(
            PreviewInfoRowContribution(id: "preview.row.sheets", order: 24, label: String(localized: "Sheets")) { entry in
                SheetFacts.shared.facts(for: entry)?.sheetCount.map { .text($0.formatted()) }
            })
        app.previewInfoRows.add(
            PreviewInfoRowContribution(id: "preview.row.delimiter", order: 25, label: String(localized: "Delimiter")) { entry in
                SheetFacts.shared.facts(for: entry)?.delimiter.map { .text($0) }
            })
        app.previewInfoRows.add(
            PreviewInfoRowContribution(id: "preview.row.sheet-encoding", order: 27, label: String(localized: "Encoding")) { entry in
                SheetFacts.shared.facts(for: entry)?.encoding.map { .text($0) }
            })

        // what the reader did, and how many sheet renderers are alive (the pane must let go of the ones the selection passed)
        app.testState.add(
            TestStateContribution(id: "preview-sheet") {
                let stats = SheetLoading.stats
                return [
                    "requests": stats.requests, "opened": stats.opened, "tables": stats.tables, "cancelled": stats.cancelled,
                    "failed": stats.failed, "inFlight": stats.inFlight, "peakInFlight": stats.peakInFlight,
                    "liveRenderers": SheetPreviewViewController.live,
                ] as [String: Any]
            })
    }
}
