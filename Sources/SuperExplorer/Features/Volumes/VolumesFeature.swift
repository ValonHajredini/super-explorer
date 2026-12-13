import AppKit
import SuperExplorerCore
import SwiftUI

/// Sidebar ▸ Locations (this Mac and every mounted drive, with an eject button on the ones you can unplug) and the disk
/// card pinned to the bottom of the sidebar; File ▸ Eject (⌘E) ejects the drive the active pane is on.
final class VolumesFeature: Feature {
    override class func register(in app: AppRegistry) {
        VolumesStore.shared.start()

        app.sidebarSections.add(
            SidebarSectionContribution(
                id: "locations", order: 30, title: String(localized: "Locations"),
                content: .items { _ in VolumesStore.shared.volumes.map(sidebarItem(for:)) },
                isOff: { !PreferencesStore.shared.preferences.showsSection("locations") }))

        app.sidebarSections.add(
            SidebarSectionContribution(
                id: "disk-card", order: 10, placement: .bottom,
                content: .view { ctx in AnyView(DiskCardView(context: ctx)) }))

        app.commands.add(
            Command(
                id: "volumes.eject", order: 100, title: String(localized: "Eject"), keys: KeyChord("cmd+e"), menu: .file(50, order: 1), symbol: "eject",
                when: { ctx in VolumesStore.shared.volume(for: ctx.path)?.canEject == true },
                run: { ctx in
                    guard let volume = VolumesStore.shared.volume(for: ctx.path), volume.canEject else { return }
                    VolumesStore.shared.eject(volume, in: ctx.window.window)
                }))

        app.testState.add(
            TestStateContribution(id: "volumes") {
                let store = VolumesStore.shared
                var disk: Any = NSNull()
                if let context = AppServices.shared.windows.focused?.context, let volume = store.volume(for: context.model.activePane.path) {
                    disk = [
                        "name": volume.name, "path": volume.path, "available": volume.available ?? -1, "total": volume.total ?? -1,
                        "caption": DiskUsage.caption(available: volume.available, total: volume.total) ?? "",
                    ] as [String: Any]
                }
                return [
                    "locations": store.volumes.map { ["name": $0.name, "path": $0.path, "kind": $0.kind.rawValue, "canEject": $0.canEject] as [String: Any] },
                    "disk": disk, "ejects": store.recordedEjects,
                ] as [String: Any]
            })
    }

    private static func sidebarItem(for volume: VolumeInfo) -> SidebarItem {
        var item = SidebarItem(id: "location.\(volume.path)", title: volume.name, symbol: volume.symbol, url: volume.url)
        guard volume.canEject else { return item }
        let eject: @MainActor (WindowContext) -> Void = { ctx in VolumesStore.shared.eject(volume, in: ctx.window) }
        item.accessory = SidebarAccessory(
            symbol: "eject.fill", label: String(localized: "Eject \(volume.name)"), identifier: "sidebar.eject:\(volume.path)", action: eject)
        item.menu = [SidebarMenuItem(id: "volumes.eject", title: String(localized: "Eject “\(volume.name)”"), run: eject)]
        return item
    }
}
