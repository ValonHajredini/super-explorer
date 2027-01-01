import AppKit
import SuperExplorerCore
import SwiftUI

/// Saved terminal setups in the footer (TM5, `Features/TerminalSetups`; the rules are Core's `TerminalSetups`).
///
/// A window set up the way the user likes — files on a project, a terminal split into the shells that serve it — is saved from the footer's
/// "Save Setup" button (or View ▸ Terminal ▸ Save Setup…) and from then on is a chip in the footer of EVERY window: click it to come back to
/// it. A setup holds layout and folders; opening one starts fresh login shells in their folders, and in them the dev servers and agents that
/// ran there (TM12, `ShellProgram`) — never any other command.
/// A chip shows what the shells of a tab that has that setup open are doing (TM6, `TerminalActivity`): it spins while something works, is
/// yellow while a program waits for the user's answer, and green when work ended in a tab nobody was looking at — until that tab is in front.
///
/// The strip sits in the status bar's CENTRE (order 5, before the selected item's path), where it takes what it needs of the room and the
/// two sides keep theirs (`StatusBarSeams.centerContent`).
final class TerminalSetupsFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.statusItems.add(
            StatusItemContribution(id: "status.terminal-setups", order: 5, region: .center) { ctx in AnyView(StatusTerminalSetupsView(context: ctx)) })
        StatusBarSeams.shared.centerContent = { ctx in
            let model = TerminalSetupsModel.shared
            return !model.setups.items.isEmpty || TerminalSetupActions.canSave(ctx.model.activeTab, setups: model.setups)
                || TerminalSetupActions.pendingUpdate(ctx.model.activeTab, setups: model.setups) != nil
        }
        // a project's folder gets another name: its setups open there
        FollowMoves.shared.register("terminal-setups", onMoves: { moves in TerminalSetupsModel.shared.change { $0.followMoves(moves) } })

        // View ▸ Terminal ▸ Save Setup…: no shortcut — every ⌘ / ⌃⌘ chord worth having is taken (⌘S Save, ⌃⌘S the sidebar, TM3's ⌃⌘ keys)
        app.commands.add(
            Command(
                id: "terminal.save-setup", order: 490, title: String(localized: "Save Setup…"),
                menu: .view(44, order: 1, submenu: String(localized: "Terminal")), symbol: "square.and.arrow.down",
                when: { TerminalSetupActions.canSave(in: $0.window) && !$0.isEditingText },
                run: { TerminalSetupActions.save(in: $0.window) }))

        // View ▸ Terminal ▸ Update Setup: the tab is a saved setup and has moved away from it — saves it over the setup, no sheet (TM8)
        app.commands.add(
            Command(
                id: "terminal.update-setup", order: 491, title: String(localized: "Update Setup"),
                menu: .view(44, order: 2, submenu: String(localized: "Terminal")), symbol: "arrow.triangle.2.circlepath",
                when: { TerminalSetupActions.pendingUpdate(in: $0.window) != nil && !$0.isEditingText },
                run: { TerminalSetupActions.updateThisTab(in: $0.window) }))

        // the tabs in the title bar say what their terminals do, saved setup or not (TM6)
        TabStripSeams.activity = { TerminalSetupsModel.shared.activity(ofTab: $0) }
        app.testState.add(TestStateContribution(id: "terminalSetups") { TerminalSetupsProbe.snapshot() })
    }
}

/// The strip in the status bar's centre: nothing at all (no width) while there is no setup and the tab cannot be saved.
struct StatusTerminalSetupsView: View {
    let context: WindowContext

    var body: some View {
        let model = TerminalSetupsModel.shared
        let tab = context.model.activeTab
        let chips = model.setups.items.map {
            TerminalSetupStripView.Chip(
                id: $0.id, name: $0.name, activity: model.activity[$0.id] ?? .idle, note: model.notes[$0.id] ?? "",
                selected: tab.setupID == $0.id)
        }
        let showsSave = TerminalSetupActions.canSave(tab, setups: model.setups)
        let updates = TerminalSetupActions.pendingUpdate(tab, setups: model.setups)
        if !chips.isEmpty || showsSave {
            TerminalSetupStrip(context: context, chips: chips, showsSave: showsSave, updatesName: updates?.name, canUpdate: tab.hasTerminal)
                .frame(height: TerminalSetupStripView.height)
                .layoutPriority(1)
        }
    }
}

private struct TerminalSetupStrip: NSViewRepresentable {
    let context: WindowContext
    let chips: [TerminalSetupStripView.Chip]
    let showsSave: Bool
    let updatesName: String?
    let canUpdate: Bool

    func makeNSView(context: Context) -> TerminalSetupStripView { TerminalSetupStripView() }

    func updateNSView(_ strip: TerminalSetupStripView, context swiftUI: Context) {
        let window = context
        strip.handlers = TerminalSetupStripView.Handlers(
            save: { [weak window] in if let window { TerminalSetupActions.save(in: window) } },
            updateThisTab: { [weak window] in if let window { TerminalSetupActions.updateThisTab(in: window) } },
            choose: { [weak window] id in if let window { TerminalSetupActions.choose(id, in: window) } },
            openInNewTab: { [weak window] id in if let window { TerminalSetupActions.openInNewTab(id, from: window) } },
            rename: { [weak window] id in if let window { TerminalSetupActions.rename(id, in: window) } },
            update: { [weak window] id in if let window { TerminalSetupActions.update(id, from: window) } },
            remove: { id in TerminalSetupActions.remove(id) })
        strip.canUpdate = canUpdate
        strip.update(chips: chips, showsSave: showsSave, updatesName: updatesName)
    }

    /// Anything from nothing to every chip: the strip takes the room it is offered, up to its natural width.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView strip: TerminalSetupStripView, context: Context) -> CGSize? {
        let natural = strip.naturalWidth
        let offered = proposal.width ?? natural
        return CGSize(width: max(0, min(natural, offered.isFinite ? offered : natural)), height: TerminalSetupStripView.height)
    }
}

enum TerminalSetupsProbe {
    /// `features.terminalSetups`: `items[{id, name, openIn {window, tab, windowNumber} | null, openCount, busy, activity, note, selected, panes, terminals}]`,
    /// `saveButtonVisible` (the focused window's strip), `strip` (what it shows and where), `lastQuestion`.
    @MainActor
    static func snapshot() -> [String: Any] {
        let model = TerminalSetupsModel.shared
        let registry = AppServices.shared.windows
        let focused = registry.focused
        let focusedTab = focused?.context.model.activeTab
        let groups = registry.tabGroups
        let items = model.setups.items.map { setup -> [String: Any] in
            let open = model.tabs(of: setup.id)
            var openIn: Any = NSNull()
            if let first = open.first {
                let window = groups.firstIndex { $0.contains { $0 === first } } ?? -1
                let tab = groups.first { $0.contains { $0 === first } }?.firstIndex { $0 === first } ?? -1
                openIn = ["window": window, "tab": tab, "windowNumber": first.window?.windowNumber ?? 0]
            }
            return [
                "id": setup.id, "name": setup.name, "openIn": openIn, "openCount": open.count, "busy": model.busy.contains(setup.id),
                "activity": (model.activity[setup.id] ?? .idle).rawValue, "note": model.notes[setup.id] ?? "",
                "selected": focusedTab?.setupID == setup.id, "panes": setup.tab.panes.count,
                "programs": setup.tab.programs.map { $0.commandLine() },
                "terminals": setup.tab.panes.filter { $0.viewMode == PaneViewMode.terminal }.count,
                "shells": setup.tab.panes.filter { $0.viewMode == PaneViewMode.terminal }.map { $0.terminalSplit?.tree.leafCount ?? 1 }.reduce(0, +),
            ]
        }
        let strip = model.strip(of: focused)
        return [
            "items": items,
            "saveButtonVisible": strip?.report["saveShown"] as? Bool ?? false,
            "updateButtonVisible": strip?.report["updateShown"] as? Bool ?? false,
            "strip": strip?.report ?? [:],
            // the focused window's tabs in the title bar, in tab order
            "tabs": AppServices.shared.windows.focused?.tabStrip?.items.map(\.activityReport) ?? [],
            "lastQuestion": model.lastQuestion,
            "file": AppServices.shared.settings.directory.appendingPathComponent("\(TerminalSetups.namespace).json").path,
            "busyIDs": Array(model.busy).sorted(),
        ]
    }
}
