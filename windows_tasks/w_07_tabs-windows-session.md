# w_07 · Tabs in the title bar, and windows that come back

- **Phase:** Phase 2 · Core explorer
- **Size:** M
- **Ports Mac story:** N2, TB1
- **Depends on:** w_04
- **Status:** done except dropping files on a tab, which waits for w_09 (file operations); tested on Windows 10 22H2 only

## Goal
Tabs like a browser, several windows, and everything back after a restart.

## Acceptance criteria
- [x] Ctrl+T new tab, Ctrl+W close, Ctrl+Tab / Ctrl+Shift+Tab switch, Ctrl+N new window, middle-click closes a tab.
- [ ] Tabs sit in the title bar; drag to reorder, drag out for a new window, drop files on a tab.
  (The first three work and are tested; dropping files on a tab needs w_09.)
- [x] Each tab has its own folder, history, selection, view and sort.
  (Only the details view exists yet: that each tab keeps its own view is tested on the saved view id.)
- [x] Quit and relaunch: every window and tab returns with its place, size and folder.
- [x] A saved folder that is gone reopens at its nearest parent; a window on an unplugged monitor comes back on screen.
- [x] Ctrl+double-click a folder opens it in a new tab.

## Windows notes
- `TabView` in a custom title bar. Port `Session`, `WindowPlacement`, `SessionSanitizer`.
- The session file is replaced atomically; a damaged one gives a normal first window.
- A `TabViewItem` needs a `Content` of its own, else WinUI's strip takes the first tab for the dragged one.

## Done when
Session Core tests pass; e2e relaunches with the same settings folder and finds its tabs.
