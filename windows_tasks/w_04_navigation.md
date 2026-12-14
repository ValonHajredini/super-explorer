# w_04 · Back, forward, up and an address bar you can type in

- **Phase:** Phase 1 · Skeleton
- **Size:** M
- **Ports Mac story:** N1
- **Depends on:** w_02
- **Status:** done (verified on Windows 10 22H2; the keys and mouse buttons with real input sent by `W04_RealInputTests`)

## Goal
Explorer-style navigation with the Mac app's memory of where you were.

## Acceptance criteria
- [x] Back / Forward / Up: Alt+Left, Alt+Right, Alt+Up, mouse side buttons; going up selects the folder you came from.
- [x] Back and Forward bring a folder back with its selection and scroll position; holding the button lists the history.
- [x] The address bar shows crumbs; a click on a crumb goes there; Ctrl+L or a click beside the crumbs turns it into a text field.
- [x] Typing a path suggests folders; Enter goes exactly where you typed, never to a late suggestion.
  - Late answers are covered by unit tests on the field model; e2e presses Enter with the real keyboard.
- [x] Accepts drive paths, `\\server\share`, `%USERPROFILE%`-style variables, `~`, quoted paths and `file://` URLs.
  - `\\server\share` is covered by unit tests of the parsing only; no real share was opened.
- [x] The window title follows the folder.

## Windows notes
- Port `NavigationHistory`, `ScrollRestoration`, `PathInput`, `PathFieldRules`.
- Path spelling on disk: fix the case per component, keep junctions and links unresolved.

## Done when
Core tests for path input pass with Windows paths; e2e covers back/forward memory and the typed path.
