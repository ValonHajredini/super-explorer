# w_02 · Open the app and browse your folders

- **Phase:** Phase 1 · Skeleton
- **Size:** M
- **Ports Mac story:** S0.1
- **Depends on:** w_01
- **Status:** not started

## Goal
The first vertical slice: a window with a sidebar, a details list and a status bar. Double-click a folder to enter it.

## Acceptance criteria
- [ ] The first window opens the user's home folder (`SE_START_PATH` overrides it, as on the Mac).
- [ ] The list shows Name, Date modified, Type and Size with real Windows icons, in Explorer's name order ("file2" before "file10").
- [ ] Double-click or Enter opens a folder; a file opens in its default app.
- [ ] Hidden and system files are hidden until asked for (Ctrl+H); hidden is the file attribute, not a leading dot.
- [ ] The sidebar lists Desktop, Documents, Downloads and the drives; a click navigates.
- [ ] The status bar says "7 items".
- [ ] An unreadable folder shows a sentence, never a crash.

## Windows notes
- Port `FileEntry`, `Sorting` (use `StrCmpLogicalW` for the order), `BrowserState`, `Formatting`.
- List with `FindFirstFileEx` (basic info, large fetch) off the UI thread.
- The feature / contribution-point architecture (`Feature`, `AppRegistry`, `Command`) is set up here: one folder per feature.

## Done when
Unit tests for the ported rules pass and an e2e test browses a fixture folder and saves a screenshot.
