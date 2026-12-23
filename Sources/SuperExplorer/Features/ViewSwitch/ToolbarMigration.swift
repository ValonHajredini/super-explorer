import Foundation
import SuperExplorerCore

/// X25: a toolbar the user customised before the View and layout pull-down saved the two items it replaced (`view-switch`,
/// `split-switch`) in its configuration. AppKit restores that list and finds no item for either, so the control would be gone. Run once
/// per window before the `NSToolbar` is made; the rewrite itself is Core's `ToolbarConfigMigration` (unit-tested).
///
/// **Under e2e the real defaults are never read or written** (the owner's own saved toolbar must not change under a test): the saved list
/// stands in as the file `<SE_USER_DATA>/e2e-toolbar-config.json` — `{"TB Item Identifiers": [...]}` — which is rewritten in place, and
/// `features.view-layout.migration` reports `before` / `after`.
@MainActor
enum ToolbarMigration {
    /// e2e only: what the last run did (`{source, before, after}`).
    private(set) static var lastRun: [String: Any] = [:]

    static func run(toolbarIdentifier: String) {
        let environment = AppServices.shared.environment
        if environment.isE2E {
            let url = environment.userData.appendingPathComponent("e2e-toolbar-config.json")
            guard let data = try? Data(contentsOf: url), let saved = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            else { return }
            let migrated = ToolbarConfigMigration.migrate(configuration: saved)
            if let migrated, let out = try? JSONSerialization.data(withJSONObject: migrated, options: [.sortedKeys]) {
                try? out.write(to: url, options: .atomic)
            }
            lastRun = [
                "source": "file", "changed": migrated != nil, "before": saved["TB Item Identifiers"] ?? [],
                "after": (migrated ?? saved)["TB Item Identifiers"] ?? [],
            ]
            return
        }
        let key = "NSToolbar Configuration \(toolbarIdentifier)"
        guard let saved = UserDefaults.standard.dictionary(forKey: key), let migrated = ToolbarConfigMigration.migrate(configuration: saved)
        else { return }
        UserDefaults.standard.set(migrated, forKey: key)
    }
}
