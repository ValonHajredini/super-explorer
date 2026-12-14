# w_11 · The right-click menu, Open with and Properties

- **Phase:** Phase 2 · Core explorer
- **Size:** L
- **Ports Mac story:** C1, I1
- **Depends on:** w_09
- **Status:** not started

## Goal
Explorer's real right-click menu, so every installed add-on works, with the app's own lines added.

## Acceptance criteria
- [ ] Right-click an item, several items or the background shows the Windows menu for that selection (7-Zip, Git, antivirus lines included).
- [ ] The app's own lines (Open in new tab, Open in new window, New group, Add to Drop Stack, Set apps…) sit in fixed places.
- [ ] Open with lists the apps for the file type, the default first, and "Choose another app".
- [ ] Alt+Enter and Properties open the system Properties window.
- [ ] Copy as path (Ctrl+Shift+C).
- [ ] Right-clicking one of several selected items keeps the selection.

## Windows notes
- Host `IContextMenu` from the shell for the selection; run slow shell extensions without freezing the window.
- Open with: `SHAssocEnumHandlers`. Properties: `SHObjectProperties`, nothing to build.
- Port `ContextMenuLayout` for the app's own blocks.

## Done when
E2e reads the built menu from state (a real popup is modal) and runs the app's lines.
