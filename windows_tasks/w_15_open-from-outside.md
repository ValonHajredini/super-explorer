# w_15 · Folders handed over by Windows open as tabs

- **Phase:** Phase 3 · Default and daily use
- **Size:** S
- **Ports Mac story:** R1 (open from outside)
- **Depends on:** w_07
- **Status:** not started

## Goal
One running app. A folder or file passed on the command line or by another app opens in it.

## Acceptance criteria
- [ ] `SuperExplorer.exe <folder>` opens the folder in a new tab of the front window; with no window, a new window.
- [ ] A file path opens its folder with the file selected (`/select,<path>` in Explorer's style is understood too).
- [ ] A second launch hands its paths to the running app and exits.
- [ ] Missing paths are skipped; at most 30 tabs per hand-over.
- [ ] Paths that arrive during launch are held until the saved windows are back.
- [ ] Starts fast enough that a double-clicked folder feels instant (budget measured and written down).

## Windows notes
- Single instance with `AppInstance` redirection. Port `OpenPaths`, `OpenQueue`.
- "Open in Super Explorer" entry in the folder right-click menu, added by the installer.

## Done when
E2e delivers paths through a seam; a real command-line launch is a hand check.
