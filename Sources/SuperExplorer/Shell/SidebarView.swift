import SuperExplorerCore
import SwiftUI

/// The sidebar: one native `List(.sidebar)` whose sections come from the `sidebarSections` contributions. Rows that
/// carry a `url` navigate the active pane and are highlighted while the pane is exactly there.
struct SidebarView: View {
    let context: WindowContext

    var body: some View {
        let model = context.model
        let sections = context.registry.sidebarSections.items
        let listSections = sections.filter { $0.placement == .list }
        let bottomSections = sections.filter { $0.placement == .bottom }
        let current = model.activePane.path

        // every row's data is read here, in the body, so what they read from an @Observable keeps the sidebar current
        let resolved: [(SidebarSectionContribution, [SidebarItem])] = listSections.map { section in
            if case .items(let make) = section.content { return (section, make(context)) }
            return (section, [])
        }
        let allItems = resolved.flatMap(\.1)
        let selected = allItems.first { $0.url?.fileNormalized == current }?.id

        List(
            selection: Binding<String?>(
                get: { selected },
                set: { newValue in
                    guard let id = newValue, let item = allItems.first(where: { $0.id == id }) else { return }
                    if let activate = item.activate {
                        activate(context)
                    } else if let url = item.url {
                        model.navigate(model.activePane.id, to: url)
                    }
                })
        ) {
            ForEach(resolved, id: \.0.id) { section, items in
                switch section.content {
                case .items:
                    Section {
                        ForEach(items) { item in row(item, current: item.id == selected).tag(item.id) }
                    } header: {
                        if let title = section.title { Text(title) }
                    }
                case .view(let make):
                    Section {
                        make(context)
                    } header: {
                        if let title = section.title { Text(title) }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .accessibilityIdentifier("sidebar")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                ForEach(bottomSections) { section in
                    if case .view(let make) = section.content { make(context) }
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ item: SidebarItem, current: Bool) -> some View {
        // a `Label` is a standard source-list row: the system sizes its icon (System Settings ▸ Appearance ▸ Sidebar icon size)
        Label {
            HStack {
                Text(item.title).lineLimit(1)
                if let trailing = item.trailingText {
                    Spacer(minLength: 4)
                    Text(trailing).font(.caption).foregroundStyle(.secondary)
                }
            }
        } icon: {
            if let symbol = item.symbol {
                Image(systemName: symbol)
            } else if let icon = item.icon {
                Image(nsImage: icon)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(item.accessibilityID)
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}
