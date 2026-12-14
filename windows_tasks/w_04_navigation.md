# w_04 · Back, forward, up and an address bar you can type in

- **Phase:** Phase 1 · Skeleton
- **Size:** M
- **Ports Mac story:** N1
- **Depends on:** w_02
- **Status:** built; unit and e2e tests pass. Open: Alt shortcuts, mouse side buttons, holding Back, Ctrl+L and a click beside the crumbs have not been tried with a real keyboard and mouse.

## Goal
Explorer-style navigation with the Mac app's memory of where you were.

## Acceptance criteria
- [ ] Back / Forward / Up: Alt+Left, Alt+Right, Alt+Up, mouse side buttons; going up selects the folder you came from.
  - Unticked: Up and its selection pass in e2e (toolbar button); the Alt keys and the side buttons are wired but were never pressed.
- [ ] Back and Forward bring a folder back with its selection and scroll position; holding the button lists the history.
  - Unticked: selection, scroll and the history list pass in e2e (the list opened through UI Automation "expand"); the press-and-hold itself was never tried with a mouse.
- [ ] The address bar shows crumbs; a click on a crumb goes there; Ctrl+L or a click beside the crumbs turns it into a text field.
  - Unticked: crumbs, a crumb click, the current crumb and Go ▸ Type a path pass in e2e; Ctrl+L and a click beside the crumbs were never tried by hand.
- [x] Typing a path suggests folders; Enter goes exactly where you typed, never to a late suggestion.
  - Late answers are covered by unit tests on the field model; e2e uses the Go button, which is what Enter calls.
- [x] Accepts drive paths, `\\server\share`, `%USERPROFILE%`-style variables, `~`, quoted paths and `file://` URLs.
  - `\\server\share` is covered by unit tests of the parsing only; no real share was opened.
- [x] The window title follows the folder.

## Windows notes
- Port `NavigationHistory`, `ScrollRestoration`, `PathInput`, `PathFieldRules`.
- Path spelling on disk: fix the case per component, keep junctions and links unresolved.

## Done when
Core tests for path input pass with Windows paths; e2e covers back/forward memory and the typed path.
