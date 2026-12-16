# w_15 · Folders handed over by Windows open as tabs

- **Phase:** Phase 3 · Default and daily use
- **Size:** S
- **Ports Mac story:** R1 (open from outside)
- **Depends on:** w_07
- **Status:** done (hand checks below)

## Goal
One running app. A folder or file passed on the command line or by another app opens in it.

## Acceptance criteria
- [x] `SuperExplorer.exe <folder>` opens the folder in a new tab of the front window; with no window, a new window.
- [x] A file path opens its folder with the file selected (`/select,<path>` in Explorer's style is understood too).
- [x] A second launch hands its paths to the running app and exits.
- [x] Missing paths are skipped; at most 30 tabs per hand-over.
- [x] Paths that arrive during launch are held until the saved windows are back.
- [x] Starts fast enough that a double-clicked folder feels instant (budget measured and written down).

## Windows notes
- Single instance with `AppInstance` redirection. Port `OpenPaths`, `OpenQueue`.
- "Open in Super Explorer" entry in the folder right-click menu, added by the installer.

## Done when
E2e delivers paths through a seam; a real command-line launch is a hand check.

## Notes (as built)
- **Single instance** is a per-user-data-folder mutex (`Local\SuperExplorer.<key>`) plus a named pipe only this user can open, not
  `AppInstance`: it is the same on every Windows the app supports, and a test's app (own user data folder) never meets another copy.
  The first launch listens from `Main`, before any window; a later launch (`SingleInstance.Send`, ~190 ms measured) sends its arguments
  and working folder, waits for "ok" and exits 0 (1 if nobody answered in 15 s).
- Rules are Core (`OpenPaths`, `OpenQueue`, `HandOver`, `InstanceKey`; `OpenPathsTests`). One folder named twice is one tab (the
  request with a file keeps the selection); `/select,<folder>` opens the parent with the folder selected (Explorer's way).
- With folders on the command line and nothing saved, the folder is the window (no extra home tab). Saved windows come back first.
- **Start time (Debug build, this machine, Windows 10 22H2):** folder listed 985 ms after the process started with nothing saved,
  1.4 s with a saved two-tab session; a hand-over to the running app takes 190 ms end to end. **Budget:** Debug <= 2 s, a
  Release build <= 1 s to the folder listed, hand-over <= 0.5 s. (The e2e asserts only a loose 15 s so a busy machine does not flake.)
- **Not done here (w_21):** the installer's "Open in Super Explorer" entry in the folder right-click menu, and w_16 registering
  the app as a folder handler. Nothing is written to the registry by this task.
- **Hand checks:** a real double-click on a folder through such an entry (needs w_21 / w_16); the running window coming to the
  front when a second launch is made from Explorer (the second process calls `AllowSetForegroundWindow` and the app `Activate()`s;
  tests never take the focus).
