# w_11 · The right-click menu, Open with and Properties

- **Phase:** Phase 2 · Core explorer
- **Size:** L
- **Ports Mac story:** C1, I1
- **Depends on:** w_09
- **Status:** built, verified on Windows 10 22H2; two criteria open (see the notes), and hand checks: the Choose another app dialog, Windows' own submenus and Share in the shown menu, Paste on a folder's menu (real clipboard), Copy as path on the real clipboard

## Goal
Explorer's real right-click menu, so every installed add-on works, with the app's own lines added.

## Acceptance criteria
- [ ] Right-click an item, several items or the background shows the Windows menu for that selection (7-Zip, Git, antivirus lines included).
      (The Windows menu is there for all three and tested. The antivirus line was seen on the test PC, in the screenshot; no test
      asserts another program's lines, and 7-Zip is not installed there.)
- [ ] The app's own lines (Open in new tab, Open in new window, New group, Add to Drop Stack, Set apps…) sit in fixed places.
      (Open in new tab and window do, and are tested. New group, Add to Drop Stack and Set apps do not exist yet; their places
      are reserved.)
- [x] Open with lists the apps for the file type, the default first, and "Choose another app".
- [x] Alt+Enter and Properties open the system Properties window.
- [x] Copy as path (Ctrl+Shift+C).
- [x] Right-clicking one of several selected items keeps the selection.

## Windows notes
- Host `IContextMenu` from the shell for the selection; run slow shell extensions without freezing the window.
- Open with: `SHAssocEnumHandlers`. Properties: `SHObjectProperties`, nothing to build.
- Port `ContextMenuLayout` for the app's own blocks.

## Done when
E2e reads the built menu from state (a real popup is modal) and runs the app's lines.
