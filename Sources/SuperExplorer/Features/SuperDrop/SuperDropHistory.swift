import AppKit
import SuperExplorerCore
import SwiftUI

/// NB11 (rule book §18.4): the last 100 transfers, both directions. The rules, the words and the two files are Core's
/// (`SuperDropHistoryStore`); this keeps the app's copy observable so the view and the test state follow.
@MainActor
@Observable
final class SuperDropHistory {
    static let shared = SuperDropHistory()

    /// Bumped on every change (and when the page is looked at again: the login helper writes its own file behind the app's back).
    private(set) var version = 0
    @ObservationIgnored private let store = SuperDropHistoryStore(settings: AppServices.shared.settings, writer: .app)

    private init() {}

    func record(_ entry: SuperDropHistoryEntry) {
        store.record(entry)
        version += 1
    }

    /// Both files, newest first.
    func entries() -> [SuperDropHistoryEntry] {
        _ = version
        return store.merged()
    }

    func refresh() { version += 1 }

    func clear() {
        store.clear()
        version += 1
    }

    /// "Show in Folder": a new tab of the front window on the folder of the first item that is still there, those items selected.
    /// Returns what it did, for the test state; an entry whose items are all gone opens nothing.
    @discardableResult
    func show(_ entry: SuperDropHistoryEntry) -> SuperDropShowPlan {
        let plan = SuperDropShowPlan.make(for: entry)
        if let folder = plan.folder, let front = AppServices.shared.windows.focused {
            front.context.openInNewTab(folder, select: plan.selected)
        }
        lastShown = ["id": entry.id, "folder": plan.folder?.path ?? "", "selected": plan.selected.map(\.path), "missing": plan.missing]
        return plan
    }

    @ObservationIgnored private(set) var lastShown: [String: Any] = [:]
}

/// Whether the map's page shows the history (in memory: the map and the list are the remembered choice, this is a look at the past).
@MainActor
@Observable
final class SuperDropHistoryPage {
    static let shared = SuperDropHistoryPage()
    var isShown = false
    private init() {}
}

/// The History page of the Super Drop tab: one line per transfer, newest first.
struct SuperDropHistoryView: View {
    var body: some View {
        let history = SuperDropHistory.shared
        let entries = history.entries()
        VStack(spacing: 0) {
            if entries.isEmpty {
                VStack(spacing: 6) {
                    Text(String(localized: "No transfers yet")).font(.title3.weight(.medium))
                    Text(String(localized: "Files you send and receive with Super Drop are listed here.")).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("superdrop.history.empty")
            } else {
                Table(entries) {
                    TableColumn(String(localized: "When")) { entry in
                        Text(entry.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                            .accessibilityIdentifier("superdrop.history.when:\(entry.id)")
                    }
                    .width(min: 110, ideal: 140)
                    TableColumn(String(localized: "Computer")) { entry in
                        Text(SuperDropHistoryText.peer(entry)).lineLimit(1)
                            .accessibilityIdentifier("superdrop.history.peer:\(entry.id)")
                    }
                    .width(min: 100, ideal: 150)
                    TableColumn(String(localized: "Files")) { entry in
                        Text(SuperDropHistoryText.summary(entry)).lineLimit(1).truncationMode(.middle)
                            .accessibilityIdentifier("superdrop.history.what:\(entry.id)")
                    }
                    .width(min: 140, ideal: 220)
                    TableColumn(String(localized: "Result")) { entry in
                        Text(SuperDropHistoryText.outcome(entry))
                            .foregroundStyle(entry.outcome == .failed ? Color.red : Color.secondary)
                            .lineLimit(1)
                            .accessibilityIdentifier("superdrop.history.outcome:\(entry.id)")
                    }
                    .width(min: 100, ideal: 180)
                    TableColumn("") { entry in
                        HistoryShowButton(entry: entry)
                    }
                    .width(min: 110, ideal: 130)
                }
                .accessibilityIdentifier("superdrop.history")
                .accessibilityLabel(String(localized: "Super Drop history"))
            }
            HStack {
                Spacer()
                Button(String(localized: "Clear History…")) { SuperDropHistoryActions.askToClear() }
                    .controlSize(.small)
                    .disabled(entries.isEmpty)
                    .accessibilityIdentifier("superdrop.history.clear")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .onAppear { history.refresh() }
    }
}

/// "Show in Folder", or "Gone" for what has been deleted or moved since.
private struct HistoryShowButton: View {
    let entry: SuperDropHistoryEntry

    var body: some View {
        let gone = !entry.paths.contains { FileManager.default.fileExists(atPath: $0) }
        if entry.paths.isEmpty {
            Text("")
        } else if gone {
            Text(String(localized: "Gone")).foregroundStyle(.tertiary)
                .accessibilityIdentifier("superdrop.history.gone:\(entry.id)")
        } else {
            Button(String(localized: "Show in Folder")) { SuperDropHistory.shared.show(entry) }
                .controlSize(.small)
                .accessibilityLabel(String(localized: "Show in Folder"))
                .accessibilityIdentifier("superdrop.history.show:\(entry.id)")
        }
    }
}

enum SuperDropHistoryActions {
    /// Clear History asks first (§18.4).
    static func askToClear() {
        PlainAlert.present(
            on: AppServices.shared.windows.focused?.window,
            title: String(localized: "Clear the Super Drop history?"),
            detail: String(localized: "This removes the list on this computer. Files that were sent or received are not touched."),
            buttons: [String(localized: "Clear History"), String(localized: "Cancel")], style: .warning
        ) { index in
            if index == 0 { SuperDropHistory.shared.clear() }
        }
    }

    /// Show the history page on the map (opening the map first).
    static func show(in context: WindowContext?) {
        SuperDropActions.open(in: context)
        SuperDropHistoryPage.shared.isShown = true
        SuperDropHistory.shared.refresh()
    }
}
