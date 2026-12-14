# w_04 · Back, forward, up and an address bar you can type in

- **Phase:** Phase 1 · Skeleton
- **Size:** M
- **Ports Mac story:** N1
- **Depends on:** w_02
- **Status:** not started

## Goal
Explorer-style navigation with the Mac app's memory of where you were.

## Acceptance criteria
- [ ] Back / Forward / Up: Alt+Left, Alt+Right, Alt+Up, mouse side buttons; going up selects the folder you came from.
- [ ] Back and Forward bring a folder back with its selection and scroll position; holding the button lists the history.
- [ ] The address bar shows crumbs; a click on a crumb goes there; Ctrl+L or a click beside the crumbs turns it into a text field.
- [ ] Typing a path suggests folders; Enter goes exactly where you typed, never to a late suggestion.
- [ ] Accepts drive paths, `\\server\share`, `%USERPROFILE%`-style variables, `~`, quoted paths and `file://` URLs.
- [ ] The window title follows the folder.

## Windows notes
- Port `NavigationHistory`, `ScrollRestoration`, `PathInput`, `PathFieldRules`.
- Path spelling on disk: fix the case per component, keep junctions and links unresolved.

## Done when
Core tests for path input pass with Windows paths; e2e covers back/forward memory and the typed path.
