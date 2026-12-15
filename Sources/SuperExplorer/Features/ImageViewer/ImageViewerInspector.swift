import AVFoundation
import AppKit
import Observation
import SuperExplorerCore
import SwiftUI

/// What the inspector shows right now.
@Observable
final class ViewerInspectorModel {
    var path = ""
    var name = ""
    var sections: [InspectorSection] = []
    var isLoading = false
}

/// **Show Inspector (⌘I): the facts of the item on show (X18).** The window's own inspector (`NSSplitViewItem(inspectorWithViewController:)`
/// on the trailing side, system glass, the toolbar's ⓘ and View's line toggle it): dimensions, file size, kind, dates, colour, DPI,
/// camera, lens, exposure, ISO, focal length, flash, date taken and the place for a picture; duration, dimensions, frame rate, codecs and
/// data rate for a video. It follows the item on show: stepping to the next one shows its facts, a turn written into the file refreshes
/// them. The facts are read off the main thread, only while the inspector is open, and a step cancels the read of the one left.
final class ViewerInspectorViewController: NSHostingController<ViewerInspectorView> {
    let model: ViewerInspectorModel
    private var task: Task<Void, Never>?

    init() {
        let model = ViewerInspectorModel()
        self.model = model
        super.init(rootView: ViewerInspectorView(model: model))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    isolated deinit { task?.cancel() }

    /// Read `url`'s facts and show them (the old ones stay until the new ones are ready).
    func show(_ url: URL, kind: ViewerItemKind) {
        task?.cancel()
        model.path = url.path
        model.name = url.lastPathComponent
        model.isLoading = true
        task = Task { [weak self] in
            let sections = await Self.read(url, kind: kind)
            guard !Task.isCancelled, let self, model.path == url.path else { return }
            model.sections = sections
            model.isLoading = false
        }
    }

    func clear() {
        task?.cancel()
        model.path = ""
        model.name = ""
        model.sections = []
        model.isLoading = false
    }

    @concurrent
    private static func read(_ url: URL, kind: ViewerItemKind) async -> [InspectorSection] {
        let values = try? url.resourceValues(forKeys: [
            .localizedTypeDescriptionKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey,
        ])
        let file = ViewerFileFacts(
            kind: values?.localizedTypeDescription ?? "", size: values?.fileSize.map(Int64.init), created: values?.creationDate,
            modified: values?.contentModificationDate)
        switch kind {
        case .picture:
            return ViewerInspector.sections(picture: PictureMetadata.read(url), file: file)
        case .video:
            guard let probed = await MediaProbe.probe(url), probed.facts.outcome == .playable || probed.facts.duration != nil else {
                return ViewerInspector.sections(video: nil, file: file)
            }
            let facts = probed.facts
            let rate = await dataRate(of: url)
            return ViewerInspector.sections(
                video: ViewerVideoFacts(
                    duration: facts.duration, width: facts.width, height: facts.height, frameRate: facts.frameRate, codecs: facts.codecs, dataRate: rate),
                file: file)
        }
    }

    /// The tracks' own estimate of the data rate (bits per second), read from the header.
    private static func dataRate(of url: URL) async -> Double? {
        let asset = MediaProbe.asset(url)
        guard let tracks = try? await asset.load(.tracks) else { return nil }
        var total: Double = 0
        for track in tracks {
            if let rate = try? await track.load(.estimatedDataRate), rate.isFinite, rate > 0 { total += Double(rate) }
        }
        return total > 0 ? total : nil
    }

    var testState: [String: Any] {
        [
            "path": model.path, "loading": model.isLoading,
            "sections": model.sections.map { section -> [String: Any] in
                [
                    "id": section.id, "title": section.title,
                    "rows": section.rows.map { ["id": $0.id, "label": $0.label, "value": $0.value] },
                ]
            },
        ]
    }
}

/// The inspector's content: sections of label / value rows, values selectable. **One grid for every section**, so the label column is one
/// column of one width — labels right-aligned against the values, as in Preview's inspector and Finder's Get Info — and not a column
/// per section.
struct ViewerInspectorView: View {
    let model: ViewerInspectorModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !model.name.isEmpty {
                    Text(model.name)
                        .font(.headline)
                        .lineLimit(2)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("inspector.name")
                }
                Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 6) {
                    ForEach(Array(model.sections.enumerated()), id: \.element.id) { index, section in
                        GridRow {
                            Text(section.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.top, index == 0 ? 0 : 10)
                                .gridCellColumns(2)
                                .accessibilityAddTraits(.isHeader)
                                .accessibilityIdentifier("inspector.section:\(section.id)")
                        }
                        ForEach(section.rows) { row in
                            GridRow {
                                Text(row.label)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.trailing)
                                    .gridColumnAlignment(.trailing)
                                Text(row.value)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("inspector.row:\(row.id)")
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("inspector.panel")
    }
}

extension ImageViewerWindowController {
    var isInspectorShown: Bool { !inspectorItem.isCollapsed }

    func toggleInspector() { setInspector(shown: !isInspectorShown) }

    func setInspector(shown: Bool) {
        guard shown != isInspectorShown else { return }
        inspectorItem.isCollapsed = !shown
        memory.showsInspector = shown
        saveMemory()
        if shown { refreshInspector() } else { inspectorViewController.clear() }
        refreshChrome()
    }

    /// The item on show changed (or its file did): the inspector, when it is open, shows its facts.
    func refreshInspector() {
        guard isInspectorShown, let url = currentURL else { return }
        inspectorViewController.show(url, kind: currentKind)
    }
}
